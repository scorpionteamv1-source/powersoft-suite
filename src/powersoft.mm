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

@interface NLMenu : NSObject
+ (instancetype)shared;
@property (nonatomic,strong) UIWindow* win;
@property (nonatomic,strong) UIView* root;
@property (nonatomic,strong) UIView* panel;
@property (nonatomic,strong) UIButton* fab;
@property (nonatomic,strong) UILabel* status;
@property (nonatomic,strong) UILabel* acct;
@property (nonatomic,strong) UITextField* lic;
@property (nonatomic,strong) UILabel* licStatus;
@property (nonatomic,assign) BOOL open;
@property (nonatomic,strong) UIScrollView* contentView;
@property (nonatomic,strong) UIView* tabBar;
@property (nonatomic,strong) NSMutableArray* tabButtons;
@property (nonatomic,assign) NSInteger tabIndex;
@end

// Pass-through window: the ESP overlay already lives at alert+1, so this one sits
// level with it and must never eat game touches. Only the panel and the badge
// claim a point; everything else returns nil and UIKit walks down to the game.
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

- (void)toast:(NSString*)t {
    self.status.text = t;
    [UIView animateWithDuration:0.15 animations:^{ self.status.alpha = 1; }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:0.3 animations:^{ self.status.alpha = 0; }];
    });
}

- (UILabel*)mkLabel:(NSString*)t frame:(CGRect)f size:(CGFloat)s color:(uint32_t)c bold:(BOOL)b {
    UILabel* l = [[UILabel alloc] initWithFrame:f];
    l.text = t; l.textColor = nl_col(c);
    l.font = b ? [UIFont systemFontOfSize:s weight:UIFontWeightBold]
               : [UIFont systemFontOfSize:s];
    l.backgroundColor = UIColor.clearColor;
    return l;
}

- (UIButton*)stepBtn:(NSString*)t frame:(CGRect)f tag:(NSInteger)tag {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.frame = f; b.tag = tag;
    b.backgroundColor = nl_col(0x24242A);
    b.layer.borderWidth = 1; b.layer.borderColor = nl_col(0x3A3A42).CGColor;
    b.layer.cornerRadius = 3;
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:nl_col(0xD8D8DC) forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightBold];
    [b addTarget:self action:@selector(stepTouch:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)paintCheck:(UIView*)box mark:(UILabel*)mark on:(BOOL)on {
    box.backgroundColor = on ? nl_col(BRAND_ACCENT) : nl_col(0x1B1B1F);
    box.layer.borderColor = (on ? nl_col(BRAND_ACCENT) : nl_col(0x3A3A42)).CGColor;
    mark.hidden = !on;
}

// ImGui-metric checkbox row: 22pt tall, 12pt box, label at 26, no card chrome.
- (UIButton*)checkRow:(CGFloat)y title:(NSString*)t on:(BOOL)on tag:(NSInteger)tag {
    UIButton* row = [UIButton buttonWithType:UIButtonTypeCustom];
    row.frame = CGRectMake(0, y, self.panel.bounds.size.width, 22);
    row.tag = tag;
    [row addTarget:self action:@selector(toggleRow:) forControlEvents:UIControlEventTouchUpInside];

    UIView* box = [[UIView alloc] initWithFrame:CGRectMake(8, 5, 12, 12)];
    box.tag = 900; box.userInteractionEnabled = NO;
    box.layer.borderWidth = 1; box.layer.cornerRadius = 2;
    [row addSubview:box];

    UILabel* mark = [self mkLabel:@"✓" frame:CGRectMake(0, -4, 12, 16) size:10 color:BRAND_ACCENT_INK bold:YES];
    mark.textAlignment = NSTextAlignmentCenter; mark.tag = 901;
    [box addSubview:mark];

    [row addSubview:[self mkLabel:t frame:CGRectMake(26, 0, row.bounds.size.width - 40, 22)
                            size:12 color:0xD8D8DC bold:NO]];
    [self paintCheck:box mark:mark on:on];
    return row;
}

- (void)toggleRow:(UIButton*)b {
    UIView* box = [b viewWithTag:900];
    UILabel* mark = (UILabel*)[box viewWithTag:901];
    BOOL on = mark.hidden;                       // hidden == off, so this is the flip
    [self paintCheck:box mark:mark on:on];
    if (b.tag == 0) { CFG.gallery = on; nl_save_bool(@"gallery", on); [self toast:on ? @"Showcase wall on" : @"Showcase wall off"]; }
    else if (b.tag == 1) { CFG.autoswap = on; nl_save_bool(@"autoswap", on); [self toast:on ? @"Auto-buy on" : @"Auto-buy off"]; }
    else if (b.tag == 4) { CFG.wintercrown = on; nl_save_bool(@"wintercrown", on); [self toast:on ? @"Winter Crown on" : @"Winter Crown off"]; }
}

// label at 26, [−] value [+] right-aligned, 24pt tall.
- (UIView*)stepRow:(CGFloat)y title:(NSString*)t value:(int)v tag:(NSInteger)tag {
    CGFloat W = self.panel.bounds.size.width;
    UIView* row = [[UIView alloc] initWithFrame:CGRectMake(0, y, W, 24)];
    [row addSubview:[self mkLabel:t frame:CGRectMake(26, 0, W - 150, 24) size:12 color:0xD8D8DC bold:NO]];
    [row addSubview:[self stepBtn:@"−" frame:CGRectMake(W - 90, 2, 20, 20) tag:1000 + tag]];
    [row addSubview:[self stepBtn:@"+" frame:CGRectMake(W - 32, 2, 20, 20) tag:2000 + tag]];
    UILabel* val = [self mkLabel:[NSString stringWithFormat:@"%d", v]
                           frame:CGRectMake(W - 68, 0, 34, 24) size:12 color:BRAND_ACCENT bold:YES];
    val.textAlignment = NSTextAlignmentCenter; val.tag = 3000 + tag;
    [row addSubview:val];
    return row;
}

- (void)stepTouch:(UIButton*)b {
    BOOL plus = b.tag >= 2000;
    NSInteger tag = plus ? b.tag - 2000 : b.tag - 1000;
    UILabel* val = (UILabel*)[self.contentView viewWithTag:3000 + tag];
    int v = 0;
    if (tag == 2) {
        v = CFG.col + (plus ? 1 : -1);
        if (v < 0) v = 0;
        if (v > 36) v = 36;
        CFG.col = v; nl_save_int(@"col", v);
    } else if (tag == 3) {
        v = CFG.rank + (plus ? 1 : -1);
        if (v < 0) v = 0;
        if (v > 500) v = 500;
        CFG.rank = v; nl_save_int(@"rank", v);
    } else {
        return;
    }
    val.text = [NSString stringWithFormat:@"%d", v];
}

- (void)build {
    CGFloat W = 300;
    CGFloat SH = [UIScreen mainScreen].bounds.size.height;
    CGFloat H = MIN(400.f, SH * 0.62f);
    CGFloat py = MAX(12.f, MIN(140.f, SH - H - 12.f));
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(24, py, W, H)];
    self.panel.backgroundColor = nl_col(0x0F0F12);
    self.panel.layer.cornerRadius = 4; self.panel.layer.masksToBounds = YES;
    self.panel.layer.borderWidth = 1; self.panel.layer.borderColor = nl_col(0x2A2A30).CGColor;
    self.panel.hidden = YES; self.panel.alpha = CFG.opacity;

    // ---- title bar (draggable)
    UIView* bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, W, 22)];
    bar.backgroundColor = nl_col(0x1B1B21);
    [bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragPanel:)]];
    [self.panel addSubview:bar];

    UIImage* mark = nl_brand_icon();
    CGFloat tx = 8;
    if (mark) {
        UIImageView* iv = [[UIImageView alloc] initWithImage:mark];
        iv.frame = CGRectMake(6, 3, 16, 16);
        iv.layer.cornerRadius = 3; iv.layer.masksToBounds = YES;
        [bar addSubview:iv];
        tx = 28;
    }
    [bar addSubview:[self mkLabel:[NSString stringWithFormat:@"%s %s", BRAND_NAME, BRAND_TAG]
                            frame:CGRectMake(tx, 0, W - 70, 22) size:12 color:0xE6E6EA bold:YES]];

    UIButton* col = [UIButton buttonWithType:UIButtonTypeCustom];
    col.frame = CGRectMake(W - 26, 2, 20, 18);
    [col setTitle:@"–" forState:UIControlStateNormal];
    [col setTitleColor:nl_col(0x9A9AA2) forState:UIControlStateNormal];
    [col addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [bar addSubview:col];

    // ---- tab strip
    self.tabBar = [[UIView alloc] initWithFrame:CGRectMake(0, 22, W, 22)];
    self.tabBar.backgroundColor = nl_col(0x141418);
    [self.panel addSubview:self.tabBar];
    NSArray* names = @[@"VISUAL", @"BATTLE", @"ACCOUNT", @"KEY"];
    self.tabButtons = [NSMutableArray array];
    CGFloat tw = W / names.count;
    for (NSUInteger i = 0; i < names.count; ++i) {
        UIButton* t = [UIButton buttonWithType:UIButtonTypeCustom];
        t.frame = CGRectMake(i * tw, 0, tw, 22);
        t.tag = 100 + i;
        [t setTitle:names[i] forState:UIControlStateNormal];
        t.titleLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightBold];
        [t addTarget:self action:@selector(selectTab:) forControlEvents:UIControlEventTouchUpInside];
        UIView* u = [[UIView alloc] initWithFrame:CGRectMake(8, 20, tw - 16, 2)];
        u.backgroundColor = nl_col(BRAND_ACCENT);
        u.tag = 1; u.hidden = YES;
        [t addSubview:u];
        [self.tabBar addSubview:t];
        [self.tabButtons addObject:t];
    }

    // ---- content
    self.contentView = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 44, W, H - 64)];
    self.contentView.showsVerticalScrollIndicator = NO;
    self.contentView.backgroundColor = UIColor.clearColor;
    [self.panel addSubview:self.contentView];

    // ---- status line
    self.status = [[UILabel alloc] initWithFrame:CGRectMake(0, H - 20, W, 20)];
    self.status.backgroundColor = nl_col(BRAND_ACCENT_DEEP);
    self.status.textColor = UIColor.whiteColor;
    self.status.textAlignment = NSTextAlignmentCenter;
    self.status.font = [UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];
    self.status.alpha = 0; self.status.userInteractionEnabled = NO;
    [self.panel addSubview:self.status];

    self.tabIndex = 0;
    [self paintTabs];
    [self rebuildContent];
}

- (void)selectTab:(UIButton*)b {
    self.tabIndex = b.tag - 100;
    [self paintTabs];
    [self rebuildContent];
    if (self.tabIndex == 2) [self refreshAcct];
}

- (void)paintTabs {
    for (UIButton* t in self.tabButtons) {
        BOOL on = (t.tag - 100) == self.tabIndex;
        [t setTitleColor:(on ? nl_col(BRAND_ACCENT) : nl_col(0x8A8A92)) forState:UIControlStateNormal];
        [t viewWithTag:1].hidden = !on;
    }
}

- (void)dragPanel:(UIPanGestureRecognizer*)g {
    if (g.state != UIGestureRecognizerStateChanged) return;
    CGPoint d = [g translationInView:self.root];
    CGRect f = self.panel.frame;
    f.origin.x += d.x; f.origin.y += d.y;
    CGSize s = self.root.bounds.size;
    if (f.origin.x < 0) f.origin.x = 0;
    if (f.origin.y < 0) f.origin.y = 0;
    if (f.origin.x + f.size.width > s.width) f.origin.x = s.width - f.size.width;
    if (f.origin.y + f.size.height > s.height) f.origin.y = s.height - f.size.height;
    self.panel.frame = f;
    [g setTranslation:CGPointZero inView:self.root];
}

- (UILabel*)section:(NSString*)t y:(CGFloat*)y {
    UILabel* l = [self mkLabel:t frame:CGRectMake(8, *y, self.panel.bounds.size.width - 16, 18)
                         size:10 color:0x7A7A82 bold:YES];
    *y += 18;
    return l;
}

- (void)rebuildContent {
    for (UIView* v in [self.contentView.subviews copy]) [v removeFromSuperview];
    CGFloat W = self.panel.bounds.size.width;
    CGFloat y = 6;

    if (self.tabIndex == 0) {                       // VISUAL
        UILabel* s = [self section:@"COLLECTION" y:&y];
        [self.contentView addSubview:s];
        [self.contentView addSubview:[self checkRow:y title:@"Showcase skin wall" on:CFG.gallery tag:0]]; y += 22;
        [self.contentView addSubview:[self stepRow:y title:@"Collector level" value:CFG.col tag:2]]; y += 26;
        [self.contentView addSubview:[self stepRow:y title:@"Display rank" value:CFG.rank tag:3]]; y += 30;

        UIButton* apply = [self stepBtn:@"APPLY" frame:CGRectMake(8, y, (W - 24) / 2, 24) tag:0];
        apply.backgroundColor = nl_col(0x1E2A22);
        apply.layer.borderColor = nl_col(BRAND_ACCENT).CGColor;
        [apply setTitleColor:nl_col(BRAND_ACCENT) forState:UIControlStateNormal];
        [apply removeTarget:self action:@selector(stepTouch:) forControlEvents:UIControlEventTouchUpInside];
        [apply addTarget:self action:@selector(applyNow) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:apply];

        UIButton* rst = [self stepBtn:@"RESTORE" frame:CGRectMake(W / 2 + 4, y, (W - 24) / 2, 24) tag:0];
        rst.backgroundColor = nl_col(0x2A1A1A);
        rst.layer.borderColor = nl_col(0x6B2A2A).CGColor;
        [rst setTitleColor:nl_col(0xE07070) forState:UIControlStateNormal];
        [rst removeTarget:self action:@selector(stepTouch:) forControlEvents:UIControlEventTouchUpInside];
        [rst addTarget:self action:@selector(restoreAll) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:rst];
        y += 32;
    }
    else if (self.tabIndex == 1) {                  // BATTLE
        UILabel* s = [self section:@"BATTLE ASSIST" y:&y];
        [self.contentView addSubview:s];
        [self.contentView addSubview:[self checkRow:y title:@"Auto-buy / swap" on:CFG.autoswap tag:1]]; y += 22;
        [self.contentView addSubview:[self checkRow:y title:@"Winter Crown passive" on:CFG.wintercrown tag:4]]; y += 26;

        UILabel* ih = [self section:@"PRIORITY ITEMS" y:&y];
        [self.contentView addSubview:ih];
        UITextField* items = [[UITextField alloc] initWithFrame:CGRectMake(8, y, W - 16, 24)];
        items.backgroundColor = nl_col(0x1B1B1F);
        items.layer.borderWidth = 1; items.layer.borderColor = nl_col(0x2E2E36).CGColor;
        items.layer.cornerRadius = 3;
        items.textColor = nl_col(0xD8D8DC);
        items.font = [UIFont fontWithName:@"Menlo" size:11] ?: [UIFont systemFontOfSize:11];
        items.text = [NSString stringWithUTF8String:CFG.items.c_str()];
        items.placeholder = @"1001,1002,1003";
        items.keyboardType = UIKeyboardTypeNumbersAndPunctuation;
        items.tag = 500;
        [items addTarget:self action:@selector(itemsChanged:) forControlEvents:UIControlEventEditingDidEnd];
        [self.contentView addSubview:items];
        y += 32;

        [self.contentView addSubview:[self mkLabel:@"probe dumps on first enable" frame:CGRectMake(8, y, W - 16, 16)
                                             size:9 color:0x6E6E76 bold:NO]]; y += 20;
    }
    else if (self.tabIndex == 2) {                  // ACCOUNT
        UILabel* s = [self section:@"SELF" y:&y];
        [self.contentView addSubview:s];
        self.acct = [self mkLabel:@"account: (open game session)" frame:CGRectMake(8, y, W - 16, 34)
                             size:11 color:0x8EE6A8 bold:NO];
        self.acct.numberOfLines = 2;
        self.acct.font = [UIFont fontWithName:@"Menlo" size:10] ?: [UIFont systemFontOfSize:10];
        [self.contentView addSubview:self.acct];
        y += 40;

        UIButton* ref = [self stepBtn:@"REFRESH" frame:CGRectMake(8, y, W - 16, 24) tag:0];
        [ref removeTarget:self action:@selector(stepTouch:) forControlEvents:UIControlEventTouchUpInside];
        [ref addTarget:self action:@selector(refreshAcct) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:ref];
        y += 32;
    }
    else {                                          // KEY
        UILabel* s = [self section:@"LICENSE" y:&y];
        [self.contentView addSubview:s];
        self.lic = [[UITextField alloc] initWithFrame:CGRectMake(8, y, W - 16, 24)];
        self.lic.backgroundColor = nl_col(0x1B1B1F);
        self.lic.layer.borderWidth = 1; self.lic.layer.borderColor = nl_col(BRAND_ACCENT).CGColor;
        self.lic.layer.cornerRadius = 3;
        self.lic.textColor = nl_col(0xD8D8DC); self.lic.tintColor = nl_col(BRAND_ACCENT);
        self.lic.font = [UIFont fontWithName:@"Menlo" size:11] ?: [UIFont systemFontOfSize:11];
        self.lic.autocapitalizationType = UITextAutocapitalizationTypeNone;
        self.lic.autocorrectionType = UITextAutocorrectionTypeNo;
        self.lic.placeholder = @"8+ characters";
        if (!CFG.license.empty()) self.lic.text = [NSString stringWithUTF8String:CFG.license.c_str()];
        [self.contentView addSubview:self.lic];
        y += 32;

        UIButton* act = [self stepBtn:(CFG.licenseOk ? @"ACTIVATED" : @"ACTIVATE")
                                frame:CGRectMake(8, y, W - 16, 24) tag:0];
        act.backgroundColor = CFG.licenseOk ? nl_col(0x1E2A22) : nl_col(0x24242A);
        act.layer.borderColor = (CFG.licenseOk ? nl_col(BRAND_ACCENT) : nl_col(0x3A3A42)).CGColor;
        [act setTitleColor:(CFG.licenseOk ? nl_col(BRAND_ACCENT) : nl_col(0xD8D8DC)) forState:UIControlStateNormal];
        [act removeTarget:self action:@selector(stepTouch:) forControlEvents:UIControlEventTouchUpInside];
        [act addTarget:self action:@selector(activate) forControlEvents:UIControlEventTouchUpInside];
        [self.contentView addSubview:act];
        y += 30;

        self.licStatus = [self mkLabel:(CFG.licenseOk ? @"bound to this device" : @"")
                                 frame:CGRectMake(8, y, W - 16, 16) size:10 color:0x7A7A82 bold:NO];
        [self.contentView addSubview:self.licStatus];
        y += 20;
    }

    self.contentView.contentSize = CGSizeMake(W, y + 6);
}

- (void)itemsChanged:(UITextField*)f {
    NSString* s = [f.text stringByReplacingOccurrencesOfString:@" " withString:@""];
    if (s.length == 0) return;
    CFG.items = s.UTF8String;
    nl_save_str(@"items", s);
    [self toast:@"Item list saved"];
}

- (void)applyNow {
    NSString* sig = [NSString stringWithFormat:@"%d.%d.%d.%d", CFG.col, CFG.rank, CFG.title, (int)[[NSDate date] timeIntervalSince1970]];
    CFG.sig = sig.UTF8String;
    nl_save_str(@"sig", sig);
    NSString* r = [NSString stringWithUTF8String:nl_run_gallery().c_str()];
    if (!r || r.length == 0) r = @"applied (local)";
    [self toast:r];
}
- (void)restoreAll {
    CFG.gallery = false; CFG.col = 0; CFG.rank = 0; CFG.title = 0;
    nl_save_bool(@"gallery", false); nl_save_int(@"col", 0); nl_save_int(@"rank", 0); nl_save_int(@"title", 0);
    CFG.sig = [NSString stringWithFormat:@"r%d", (int)[[NSDate date] timeIntervalSince1970]].UTF8String;
    nl_save_str(@"sig", [NSString stringWithUTF8String:CFG.sig.c_str()]);
    nl_run_gallery();
    [self toast:@"Restored"];
}
- (void)refreshAcct {
    nl_refresh_account();
    if (g_acct.ok) {
        self.acct.text = [NSString stringWithFormat:@"uid %s · lv %s\n%s · rank %s",
            g_acct.uid.c_str(), g_acct.level.c_str(),
            g_acct.name.empty()?"?":g_acct.name.c_str(), g_acct.rank.c_str()];
    } else {
        self.acct.text = @"account: not signed in / lua state pending";
    }
}
- (void)activate {
    NSString* k = [self.lic.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (k.length >= 8) {
        CFG.license = k.UTF8String; CFG.licenseOk = true;
        nl_save_str(@"license", k); nl_save_bool(@"license_ok", true);
        self.licStatus.text = @"Activated (local)"; self.licStatus.textColor = nl_col(BRAND_ACCENT);
        [self toast:@"License activated"];
    } else {
        self.licStatus.text = @"Key too short"; self.licStatus.textColor = nl_col(0xFF6B6B);
    }
}

- (void)toggleOpen {
    self.open = !self.open;
    self.panel.hidden = !self.open;
    if (self.open) {
        [self.root bringSubviewToFront:self.panel];
        [self.root bringSubviewToFront:self.fab];
        [self refreshAcct];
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
    root.userInteractionEnabled = YES;
    vc.view = root;
    self.win.rootViewController = vc;
    self.win.hidden = NO;
    self.root = root;

    [self build];
    [root addSubview:self.panel];

    self.fab = [UIButton buttonWithType:UIButtonTypeCustom];
    self.fab.frame = CGRectMake(12, 90, 46, 46);
    self.fab.layer.cornerRadius = 23;
    self.fab.backgroundColor = [nl_col(0x10231A) colorWithAlphaComponent:0.92];
    self.fab.layer.borderWidth = 1.5; self.fab.layer.borderColor = nl_col(BRAND_ACCENT).CGColor;
    self.fab.layer.masksToBounds = YES;

    UIImage* fabIcon = nl_brand_icon();
    if (fabIcon) {
        // icon fills the badge; the accent ring stays visible around it
        UIImageView* iv = [[UIImageView alloc] initWithImage:fabIcon];
        iv.frame = CGRectMake(3, 3, 40, 40);
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.layer.cornerRadius = 20; iv.layer.masksToBounds = YES;
        iv.userInteractionEnabled = NO;
        [self.fab addSubview:iv];
        [self.fab setTitle:@"" forState:UIControlStateNormal];
    } else {
        [self.fab setTitle:nl_brand_monogram() forState:UIControlStateNormal];
        [self.fab setTitleColor:nl_col(BRAND_ACCENT) forState:UIControlStateNormal];
        self.fab.titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBlack];
    }
    [self.fab addTarget:self action:@selector(toggleOpen) forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:self.fab];

    if (CFG.hidden) self.fab.hidden = YES;
}

- (void)close { if (self.open) [self toggleOpen]; }
@end

// ------------------------------------------------------------------ driver
static void nl_tick() {
    static double lastGallery = 0, lastAcct = 0, lastAS = 0;
    double now = CFAbsoluteTimeGetCurrent();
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
