#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <cctype>
#include <string>
#include <vector>
#include <map>
#include <algorithm>

// TIFFANY game module v6
// - ESP projection via Camera.WorldToViewportPoint (normalized 0..1 coords)
// - unit auto-detect (cm vs m) -> correct head height + distance
// - minimum box height so boxes are always visible even if units are off
// - richer on-screen stats: n (objects) / val (valid) / inf (in front) / vis (on screen)
// - per-candidate hp/name field offsets
// - drone: native fov captured at enable, restored at disable, zoom 1.6x = normal

typedef struct { float x, y, z; } GVec3;
typedef struct { float x, y, z, w; } GQuat;

static bool g_rd(uintptr_t a, void* o, size_t n) {
    if (!a || !n) return false;
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a,
                             (mach_vm_size_t)n, (mach_vm_address_t)o, &got) == KERN_SUCCESS && got == n;
}
template <typename T> static T g_get(uintptr_t a) { T v{}; g_rd(a, &v, sizeof(T)); return v; }

// ---------------- il2cpp ----------------
typedef void IL2Domain; typedef void IL2Image; typedef void IL2Class; typedef void IL2Obj;
typedef void IL2Type; typedef void IL2Method; typedef void IL2Field; typedef void IL2Array;

typedef IL2Domain* (*f_dom)(void);
typedef const void** (*f_asm)(IL2Domain*, size_t*);
typedef IL2Image* (*f_img)(const void*);
typedef const char* (*f_imgname)(IL2Image*);
typedef IL2Class* (*f_cls)(IL2Image*, const char*, const char*);
typedef const char* (*f_clsname)(IL2Class*);
typedef IL2Class* (*f_objcls)(IL2Obj*);
typedef IL2Field* (*f_field)(IL2Class*, const char*);
typedef IL2Field* (*f_fields)(IL2Class*, void**);
typedef const char* (*f_fieldname)(IL2Field*);
typedef size_t (*f_foff)(IL2Field*);
typedef IL2Type* (*f_ctype)(IL2Class*);
typedef IL2Obj* (*f_tobj)(IL2Type*);
typedef IL2Method* (*f_meth)(IL2Class*, const char*, int);
typedef IL2Obj* (*f_invoke)(const IL2Method*, void*, void**, IL2Obj**);
typedef IL2Domain* (*f_attach)(IL2Domain*);
typedef IL2Class* (*f_parent)(IL2Class*);
typedef size_t (*f_imgcount)(IL2Image*);
typedef IL2Class* (*f_imgclass)(IL2Image*, size_t);

static f_dom P_dom; static f_asm P_asm; static f_img P_img; static f_imgname P_imgname;
static f_imgcount P_imgcount; static f_imgclass P_imgclass;
static f_cls P_cls; static f_clsname P_clsname; static f_objcls P_objcls;
static f_field P_field; static f_foff P_foff; static f_ctype P_ctype; static f_tobj P_tobj;
static f_fields P_fields; static f_fieldname P_fieldname;
static f_meth P_meth; static f_invoke P_invoke; static f_attach P_attach; static f_parent P_parent;
static IL2Domain* g_domain = nullptr;

#define LD(f, n) f = (decltype(f))dlsym(RTLD_DEFAULT, n)

static bool il2_load(void) {
    LD(P_dom, "il2cpp_domain_get");
    LD(P_asm, "il2cpp_domain_get_assemblies");
    LD(P_img, "il2cpp_assembly_get_image");
    LD(P_imgname, "il2cpp_image_get_name");
    LD(P_cls, "il2cpp_class_from_name");
    LD(P_clsname, "il2cpp_class_get_name");
    LD(P_objcls, "il2cpp_object_get_class");
    LD(P_field, "il2cpp_class_get_field_from_name");
    LD(P_fields, "il2cpp_class_get_fields");
    LD(P_fieldname, "il2cpp_field_get_name");
    LD(P_foff, "il2cpp_field_get_offset");
    LD(P_ctype, "il2cpp_class_get_type");
    LD(P_tobj, "il2cpp_type_get_object");
    LD(P_meth, "il2cpp_class_get_method_from_name");
    LD(P_invoke, "il2cpp_runtime_invoke");
    LD(P_attach, "il2cpp_thread_attach");
    LD(P_parent, "il2cpp_class_get_parent");
    LD(P_imgcount, "il2cpp_image_get_class_count");
    LD(P_imgclass, "il2cpp_image_get_class");
    if (!P_dom || !P_asm || !P_img || !P_cls || !P_meth || !P_invoke) return false;
    g_domain = P_dom();
    if (g_domain && P_attach) P_attach(g_domain);
    return g_domain != nullptr;
}

static int il2_len(IL2Array* a) { return a ? (int)g_get<int32_t>((uintptr_t)a + 0x18) : 0; }
static IL2Obj* il2_at(IL2Array* a, int i) {
    return a ? (IL2Obj*)g_get<uintptr_t>((uintptr_t)a + 0x20 + 8 * (uintptr_t)i) : nullptr;
}
static IL2Obj* il2_call(IL2Method* m, void* obj, void** p) {
    if (!m) return nullptr;
    IL2Obj* e = nullptr;
    IL2Obj* r = P_invoke(m, obj, p, &e);
    return e ? nullptr : r;
}

// ---------------- state ----------------
static IL2Image* g_core = nullptr;
static IL2Class *K_obj = nullptr, *K_comp = nullptr, *K_tr = nullptr, *K_cam = nullptr;
static IL2Class *K_skinned = nullptr, *K_anim = nullptr;
static IL2Method *M_getTr = nullptr, *M_getPos = nullptr, *M_setRot = nullptr, *M_getRot = nullptr;
static IL2Method *M_trKids = nullptr, *M_trChild = nullptr, *M_trParent = nullptr;
static IL2Method *M_camMain = nullptr, *M_camAll = nullptr, *M_camGetFov = nullptr, *M_camSetFov = nullptr;
static IL2Method *M_camW2VP = nullptr;
static IL2Method *M_getGO = nullptr, *M_objName = nullptr, *M_getScale = nullptr;  // creep filter + scale probe
static IL2Method *M_camPix = nullptr;   // aspect-glitch probe: real render rect vs screen
static IL2Method *M_getScene = nullptr, *M_sceneName = nullptr;  // scene gate (lobby vs battle)
static std::string g_sceneName = "-";
static IL2Method *M_find = nullptr, *M_findBy = nullptr;
static IL2Obj* g_objType = nullptr;
static IL2Class* g_heroCls = nullptr;
static IL2Obj* g_heroType = nullptr;
static size_t O_hp = 0, O_maxhp = 0, O_name = 0;
static int g_state = 0;
static float g_nativeFov = 0;
static float g_lastApplied = 0;
static bool g_prevDrone = false;
static double g_t0 = 0, g_lastBoot = 0;
static int g_scans = 0;
static int g_rescans = 0;
static int g_rounds = 0;
static bool g_locked = false;
static bool g_confident = false;
static bool g_manual = false;
static bool g_inited = false;
static bool g_cands_ready = false;
static double g_lastDiscover = 0;

static std::vector<IL2Class*> g_cands;
static std::vector<int> g_candCount;
static int g_candIdx = 0;
static double g_candSince = 0;
// movement tracking (needed by set_candidate below, so declared here)
static int g_moveCount = 0;
static double g_lastMoveTime = 0;
static double g_lastVisTime = 0;
static bool g_battleCam = false;   // set in gm_frame: battle camera sits high (|camY|>=8)
static bool ci(const std::string& s, const char* t);   // fwd for battle_now below

// FIX (glitch): "in battle" = units seen on screen within the last 15s. All
// debug panels + the tap box gate on this, so splash/lobby/loading stay clean
// instead of overlay blocks sitting on the MLBB logo and lobby art.
static bool battle_now(void) {
    // FIX (glitch): the vis-sticky test alone fires in the LOBBY too (showroom
    // models project as "visible units") -- that was the poster/lobby boxes.
    // Scene name is the hard gate; vis-sticky is only the fallback.
    if (!g_sceneName.empty() && g_sceneName != "-") {
        const std::string& s = g_sceneName;
        if (ci(s, "lobby") || ci(s, "login") || ci(s, "loading") ||
            ci(s, "splash") || ci(s, "menu") || ci(s, "home")) return false;
        if (ci(s, "battle") || ci(s, "match") || ci(s, "arena") ||
            ci(s, "gameplay") || ci(s, "inbattle")) return true;
    }
    // FIX (poster flash): unknown scene name must NOT fall open on the vis
    // test -- lobby showroom models are "visible" too. Require the high
    // battle camera as well, so the first seconds on the poster stay clean.
    return g_battleCam && g_lastVisTime > 0 && (CFAbsoluteTimeGetCurrent() - g_lastVisTime) < 15.0;
}
static std::map<void*, GVec3> g_lastPos;
static std::map<void*, float> g_moveAccum;
static int g_imgCount = 0, g_totalObjs = 0, g_enumMode = 0;
static IL2Class* K_res = nullptr;
static IL2Method* M_resFind = nullptr;
// named-class scan (searches every assembly for hero-like class names)
static bool g_namedScanned = false;
static std::vector<IL2Class*> g_namedCls;
static std::vector<std::string> g_namedName;
static std::vector<int> g_namedCount;
static int g_namedPick = -1;
static int g_namedPickRank = -1;
// unit classes found by their FIELDS (hp) - works even when every hero has its own class
static std::vector<IL2Class*> g_unitClasses;
static std::map<IL2Class*, uintptr_t> g_hpOff;
static std::map<IL2Class*, uintptr_t> g_maxOff, g_nameOff;
static std::vector<IL2Class*> g_rendCls;   // view/renderer classes (hero models)

static std::string g_stage = "boot";
static std::vector<std::string> g_diag;

static void dlog(const char* fmt, ...) {
    char buf[512];
    va_list ap; va_start(ap, fmt); vsnprintf(buf, sizeof(buf), fmt, ap); va_end(ap);
    if (g_diag.size() < 60) g_diag.push_back(std::string(buf));
    NSLog(@"[TIFFANY] %s", buf);
}

static bool pref(const char* k, bool def) {
    NSString* key = [NSString stringWithUTF8String:k];
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return v ? [[NSUserDefaults standardUserDefaults] boolForKey:key] : def;
}
static float preff(const char* k, float def) {
    NSString* key = [NSString stringWithUTF8String:k];
    return [[NSUserDefaults standardUserDefaults] objectForKey:key]
           ? [[NSUserDefaults standardUserDefaults] floatForKey:key] : def;
}
static std::string lower(std::string s) {
    for (auto& c : s) c = (char)tolower((unsigned char)c);
    return s;
}
static bool ci(const std::string& s, const char* t) {
    return lower(s).find(lower(std::string(t))) != std::string::npos;
}
static std::string cname(IL2Class* k) {
    const char* n = (k && P_clsname) ? P_clsname(k) : nullptr;
    return n ? std::string(n) : std::string("?");
}
static IL2Obj* type_of(IL2Class* k) {
    if (!k || !P_ctype || !P_tobj) return nullptr;
    IL2Type* t = P_ctype(k);
    return t ? P_tobj(t) : nullptr;
}
// offset of an hp-ish field, walking up the parent classes (units may inherit it)
static uintptr_t unit_field_off(IL2Class* k) {
    if (!k || !P_field) return 0;
    const char* hn[] = { "hp", "Hp", "HP", "health", "curHp", "HpValue", "mHp", "hpValue" };
    IL2Class* c = k;
    for (int g = 0; c && g < 8; ++g) {
        for (int i = 0; i < 8; ++i) {
            IL2Field* f = P_field(c, hn[i]);
            if (f) return P_foff(f);
        }
        if (!P_parent) break;
        c = P_parent(c);
    }
    return 0;
}
// same parent-walk for the max-hp and name fields (health-bar fraction + Name ESP)
static uintptr_t unit_maxhp_off(IL2Class* k) {
    if (!k || !P_field) return 0;
    const char* mn[] = { "maxHp", "maxHealth", "max_hp", "HpMax", "hpMax", "mMaxHp", "MaxHp", "HPValue" };
    IL2Class* c = k;
    for (int g = 0; c && g < 8; ++g) {
        for (int i = 0; i < 8; ++i) { IL2Field* f = P_field(c, mn[i]); if (f) return P_foff(f); }
        if (!P_parent) break; c = P_parent(c);
    }
    return 0;
}
static uintptr_t unit_name_off(IL2Class* k) {
    if (!k || !P_field) return 0;
    const char* nn[] = { "name", "playerName", "heroName", "nickName", "Name", "mName", "player_name" };
    IL2Class* c = k;
    for (int g = 0; c && g < 8; ++g) {
        for (int i = 0; i < 7; ++i) { IL2Field* f = P_field(c, nn[i]); if (f) return P_foff(f); }
        if (!P_parent) break; c = P_parent(c);
    }
    return 0;
}
static float rd_hp_at(IL2Obj* o, uintptr_t off) {   // hp may be float or int field
    if (!o || !off) return 100.f;
    float v = g_get<float>((uintptr_t)o + off);
    if (v > 0.f && v < 1.0e7f) return v;
    int iv = g_get<int32_t>((uintptr_t)o + off);
    if (iv > 0 && iv < 10000000) return (float)iv;
    return v;
}

static bool is_component(IL2Class* k) {
    if (!k) return false;
    IL2Class* c = k;
    int guard = 0;
    while (c && guard++ < 64) {
        if (c == K_comp) return true;
        if (!P_parent) break;
        c = P_parent(c);
    }
    return false;
}
static IL2Obj* find_all(IL2Obj* typeObj, int* count) {
    *count = 0;
    if (!typeObj) return nullptr;
    if (M_find) {
        void* p[1] = { typeObj };
        IL2Obj* a = il2_call(M_find, nullptr, p);
        *count = il2_len((IL2Array*)a);
        if (*count > 0) { g_enumMode = 1; return a; }
    }
    if (M_findBy) {
        int32_t sm = 0;
        void* p[2] = { typeObj, &sm };
        IL2Obj* a = il2_call(M_findBy, nullptr, p);
        *count = il2_len((IL2Array*)a);
        if (*count > 0) { g_enumMode = 2; return a; }
    }
    if (M_resFind) {
        void* p[1] = { typeObj };
        IL2Obj* a = il2_call(M_resFind, nullptr, p);
        *count = il2_len((IL2Array*)a);
        if (*count > 0) { g_enumMode = 3; return a; }
    }
    return nullptr;
}

// ---------------- named class search ----------------
// Unity engine internals: never draw on these (Transform=n=83 mystery solved)
static bool engine_base(const std::string& nm) {
    if (nm.empty()) return true;
    return ci(nm, "transform") || ci(nm, "gameobject") || ci(nm, "monobehaviour") ||
           ci(nm, "behaviour") || ci(nm, "component") || ci(nm, "renderer") ||
           ci(nm, "collider") || ci(nm, "rigidbody") || ci(nm, "scene") ||
           ci(nm, "prefab") || ci(nm, "canvas") || ci(nm, "camera") ||
           ci(nm, "material") || ci(nm, "shader") || ci(nm, "texture") ||
           ci(nm, "sprite") || ci(nm, "mesh") || ci(nm, "animation") ||
           ci(nm, "pool") || ci(nm, "singleton") || ci(nm, "coroutine") ||
           ci(nm, "scriptable") || ci(nm, "assetbundle") || ci(nm, "addressable");
}

// game-side junk we never want to draw on
static bool junk_name(const std::string& nm) {
    if (nm.empty() || engine_base(nm)) return true;
    return ci(nm, "data") || ci(nm, "config") || ci(nm, "effect") || ci(nm, "skin") ||
           ci(nm, "manager") || ci(nm, "mgr") || ci(nm, "ui") || ci(nm, "text") ||
           ci(nm, "audio") || ci(nm, "font") || ci(nm, "clip") ||
           ci(nm, "loading") || ci(nm, "image") || ci(nm, "rect") ||
           ci(nm, "particle") || ci(nm, "trail") || ci(nm, "vfx") || ci(nm, "flare") ||
           ci(nm, "glow") || ci(nm, "bezier") || ci(nm, "util") || ci(nm, "script") ||
           ci(nm, "profil") || ci(nm, "scan") || ci(nm, "animator") ||
           ci(nm, "projectile") || ci(nm, "missile") || ci(nm, "bullet") || ci(nm, "skill") ||
           ci(nm, "summon") || ci(nm, "damage") || ci(nm, "buff") || ci(nm, "aura") ||
           ci(nm, "marker") || ci(nm, "cursor") || ci(nm, "indicator") || ci(nm, "guide") ||
           ci(nm, "shadow") || ci(nm, "decal") || ci(nm, "sound") || ci(nm, "voice") ||
           ci(nm, "joystick") || ci(nm, "arrow") || ci(nm, "ring") || ci(nm, "button") ||
           ci(nm, "panel") || ci(nm, "window") || ci(nm, "layout") || ci(nm, "localize") ||
           ci(nm, "spine") || ci(nm, "helper") || ci(nm, "timer") || ci(nm, "input") ||
           ci(nm, "network") || ci(nm, "frame") || ci(nm, "module") || ci(nm, "system") ||
           ci(nm, "tween") || ci(nm, "sendmessage") || ci(nm, "handler") || ci(nm, "entry") ||
           ci(nm, "alpha") || ci(nm, "walker") || ci(nm, "proxy") || ci(nm, "wrapper") ||
           ci(nm, "factory") || ci(nm, "builder") || ci(nm, "loader") || ci(nm, "updater") ||
           ci(nm, "unity") || ci(nm, "video") || ci(nm, "native") || ci(nm, "playerentry");
}

static std::string rd_name(uintptr_t str);   // fwd: defined in the frame section below
static std::string go_name(IL2Obj* comp);    // fwd: defined just below monster_obj()

// FIX (ESP): creeps/minions must never get boxes. Class names and (for the
// renderer/view paths) GameObject names carry the tell: creep, minion,
// soldier, siege, lane unit. Hero classes/models are named after the hero.
static bool creep_name(const std::string& s) {
    return ci(s, "creep") || ci(s, "minion") || ci(s, "soldier") ||
           ci(s, "siege") || ci(s, "laneunit") || ci(s, "lane_unit") ||
           ci(s, "turtle") || ci(s, "lord") || ci(s, "jungle") ||
           ci(s, "monster") || ci(s, "crab") || ci(s, "golem") ||
           ci(s, "wolf") || ci(s, "wild") || ci(s, "scuttler") ||
           ci(s, "animal") || ci(s, "beast") ||
           // FIX (jungle boxes): MLBB neutral camps, named per creep not per class
           ci(s, "litho") || ci(s, "wanderer") || ci(s, "fiend") ||
           ci(s, "buff") || ci(s, "scorpion") || ci(s, "vespid") ||
           ci(s, "wisp") || ci(s, "beetle") || ci(s, "spider") ||
           ci(s, "horned") || ci(s, "serpent") || ci(s, "sting") ||
           ci(s, "thorn") || ci(s, "ancient") || ci(s, "spawn") ||
           ci(s, "statue") || ci(s, "totem") || ci(s, "crystal") ||
           ci(s, "turret") || ci(s, "tower") ||
           ci(s, "rock") || ci(s, "plant");
}
// one gate for every strategy: class name OR GameObject name says "not a hero"
static bool monster_obj(IL2Obj* o) {
    if (!o) return false;
    if (P_objcls) {
        IL2Class* k = P_objcls(o);
        if (k && creep_name(cname(k))) return true;
    }
    std::string gn = go_name(o);
    return !gn.empty() && creep_name(gn);
}
static std::string go_name(IL2Obj* comp) {
    if (!comp || !M_getGO || !M_objName) return "";
    IL2Obj* go = il2_call(M_getGO, comp, nullptr);
    if (!go) return "";
    IL2Obj* sn = il2_call(M_objName, go, nullptr);
    return sn ? rd_name((uintptr_t)sn) : "";
}

// how hero-like a class name is (higher = more likely the thing we want boxes on)
static int name_rank(const std::string& nm) {
    if (nm.empty() || junk_name(nm)) return -1;
    if (ci(nm, "basehero") || ci(nm, "herobase")) return 130;
    if (ci(nm, "entityhero")) return 125;
    if (ci(nm, "hero")) return 120;
    if (ci(nm, "legend")) return 118;          // MLBB: BaseLegend = hero/actor class
    if (ci(nm, "baseactor")) return 100;
    if (ci(nm, "actor")) return 95;
    if (ci(nm, "baseunit") || ci(nm, "combatunit") || ci(nm, "gameunit")) return 90;
    if (ci(nm, "unit")) return 85;
    if (ci(nm, "battleplayer")) return 80;
    if (ci(nm, "player")) return 75;
    if (ci(nm, "character")) return 70;
    if (ci(nm, "soldier") || ci(nm, "creep")) return 40;
    if (ci(nm, "minion")) return 35;
    if (ci(nm, "monster")) return 30;
    if (ci(nm, "turret") || ci(nm, "tower")) return 10;
    return -1;
}

// walk every image/class once and remember the hero-like names
static void scan_named_classes(void) {
    g_namedScanned = true;
    g_namedCls.clear(); g_namedName.clear(); g_namedCount.clear();
    if (!g_domain || !P_asm || !P_imgcount || !P_imgclass) { dlog("named: enum missing"); return; }
    size_t n = 0;
    const void** asms = P_asm(g_domain, &n);
    int keep = 0;
    for (size_t i = 0; i < n; ++i) {
        IL2Image* im = P_img(asms[i]);
        if (!im) continue;
        size_t cc = P_imgcount(im);
        for (size_t c = 0; c < cc; ++c) {
            IL2Class* k = P_imgclass(im, c);
            if (!k) continue;
            std::string nm = cname(k);
            if (name_rank(nm) < 0) continue;
            if (K_comp && !is_component(k)) continue;   // needs a Transform to be drawable
            g_namedCls.push_back(k);
            g_namedName.push_back(nm);
            g_namedCount.push_back(0);
            keep++;
        }
    }
    // keep only the most hero-like names (bounds the per-scan object enumeration cost)
    if (g_namedCls.size() > 24) {
        std::vector<size_t> ord(g_namedCls.size());
        for (size_t i = 0; i < ord.size(); ++i) ord[i] = i;
        std::stable_sort(ord.begin(), ord.end(), [](size_t a, size_t b) {
            return name_rank(g_namedName[a]) > name_rank(g_namedName[b]);
        });
        std::vector<IL2Class*> c2; std::vector<std::string> n2; std::vector<int> k2;
        for (size_t i = 0; i < 24; ++i) {
            c2.push_back(g_namedCls[ord[i]]);
            n2.push_back(g_namedName[ord[i]]);
            k2.push_back(0);
        }
        g_namedCls.swap(c2); g_namedName.swap(n2); g_namedCount.swap(k2);
        keep = 24;
    }
    dlog("named: %d classes", keep);
}

// refresh live object counts + pick the best named class
static void refresh_named(void) {
    if (!g_namedScanned) scan_named_classes();
    if (g_namedCls.empty()) { g_namedPick = -1; g_namedPickRank = -1; g_confident = false; return; }
    int best = -1, bestScore = -100000;
    for (size_t i = 0; i < g_namedCls.size(); ++i) {
        int cnt = 0;
        find_all(type_of(g_namedCls[i]), &cnt);
        g_namedCount[i] = cnt;
        if (cnt <= 0 || cnt > 200) continue;
        int r = name_rank(g_namedName[i]);
        int sc = r * 10;
        // heroes: a handful of instances (1-12). minions/towers are many.
        if (r >= 70) {
            if (cnt >= 1 && cnt <= 12) sc += 40;
            else if (cnt <= 30) sc += 10;
        } else {
            if (cnt > 12) sc += 5;
        }
        if (sc > bestScore) { bestScore = sc; best = (int)i; }
    }
    g_namedPick = best;
    g_namedPickRank = best >= 0 ? name_rank(g_namedName[best]) : -1;
    if (best < 0) g_confident = false;
    for (size_t i = 0; i < g_namedName.size(); ++i) {
        if (g_namedCount[i] > 0)
            dlog("named #%zu %s n=%d%s", i, g_namedName[i].c_str(), g_namedCount[i],
                 (int)i == g_namedPick ? " <=" : "");
    }
}

// resolve hp / maxhp / name offsets for the active candidate class
static void resolve_fields(void) {
    O_hp = O_maxhp = O_name = 0;
    if (!g_heroCls || !P_field) return;
    const char* hn[] = { "hp", "health", "Hp", "HP", "HpValue", "curHp", "mHp", "hpValue", "HPValue" };
    const char* mn[] = { "maxHp", "maxHealth", "max_hp", "HpMax", "hpMax", "mMaxHp", "MaxHp" };
    const char* nn[] = { "name", "playerName", "heroName", "nickName", "Name", "mName" };
    for (int i = 0; i < 9 && !O_hp; ++i) { IL2Field* f = P_field(g_heroCls, hn[i]); if (f) O_hp = P_foff(f); }
    for (int i = 0; i < 7 && !O_maxhp; ++i) { IL2Field* f = P_field(g_heroCls, mn[i]); if (f) O_maxhp = P_foff(f); }
    for (int i = 0; i < 6 && !O_name; ++i) { IL2Field* f = P_field(g_heroCls, nn[i]); if (f) O_name = P_foff(f); }
}

// ---------------- boot / discover ----------------
static void write_diag(void) {
    NSMutableString* s = [NSMutableString string];
    [s appendFormat:@"stage: %s\n", g_stage.c_str()];
    for (auto& l : g_diag) [s appendFormat:@"%s\n", l.c_str()];
    NSString* docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    NSString* p = [docs stringByAppendingPathComponent:@"tiffany_diag.txt"];
    [s writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSLog(@"[TIFFANY] diag -> %@", p);
}

static void set_candidate(int i) {
    if (g_cands.empty()) return;
    if (i < 0) i = 0;
    if (i >= (int)g_cands.size()) i = 0;
    g_candIdx = i;
    g_heroCls = g_cands[i];
    g_heroType = type_of(g_heroCls);
    resolve_fields();
    g_lastPos.clear();
    g_moveAccum.clear();
    g_moveCount = 0;
    g_candSince = CFAbsoluteTimeGetCurrent();
    NSLog(@"[TIFFANY] candidate %d/%zu %s hp=%zu name=%zu",
          i + 1, g_cands.size(), cname(g_heroCls).c_str(), O_hp, O_name);
}

static void il2_init(void) {
    g_diag.clear();
    dlog("esp:%d aim:%d drone:%d zoom:%.1f",
         pref("TIFFANY_esp_enable", false) ? 1 : 0,
         pref("TIFFANY_aim_enable", false) ? 1 : 0,
         pref("TIFFANY_drone_enable", false) ? 1 : 0,
         preff("TIFFANY_drone_zoom", 1.6f));

    if (!g_domain && !il2_load()) { g_stage = "no il2cpp symbols"; dlog("il2cpp: MISSING"); return; }
    dlog("il2cpp: ok");

    size_t n = 0;
    const void** asms = P_asm(g_domain, &n);
    g_imgCount = (int)n;
    dlog("images: %zu", n);

    g_core = nullptr;
    for (size_t i = 0; i < n; ++i) {
        IL2Image* im = P_img(asms[i]);
        if (!im) continue;
        const char* nm = P_imgname(im);
        if (nm && strstr(nm, "UnityEngine.CoreModule")) { g_core = im; break; }
    }
    if (!g_core) { g_stage = "no CoreModule"; dlog("core: MISSING"); return; }
    dlog("core: ok");

    K_obj  = P_cls(g_core, "UnityEngine", "Object");
    K_comp = P_cls(g_core, "UnityEngine", "Component");
    K_tr   = P_cls(g_core, "UnityEngine", "Transform");
    K_cam  = P_cls(g_core, "UnityEngine", "Camera");
    K_res  = P_cls(g_core, "UnityEngine", "Resources");
    K_skinned = P_cls(g_core, "UnityEngine", "SkinnedMeshRenderer");
    K_anim    = P_cls(g_core, "UnityEngine", "Animator");
    dlog("cls: obj=%d comp=%d tr=%d cam=%d res=%d sk=%d an=%d", K_obj ? 1 : 0, K_comp ? 1 : 0,
         K_tr ? 1 : 0, K_cam ? 1 : 0, K_res ? 1 : 0, K_skinned ? 1 : 0, K_anim ? 1 : 0);
    if (!K_obj || !K_cam) { g_stage = "no Object/Camera"; return; }

    M_getTr     = K_comp ? P_meth(K_comp, "get_transform", 0) : nullptr;
    M_getGO     = K_comp ? P_meth(K_comp, "get_gameObject", 0) : nullptr;
    M_objName   = P_meth(K_obj, "get_name", 0);
    M_getScale  = K_tr ? P_meth(K_tr, "get_localScale", 0) : nullptr;
    M_getPos    = K_tr ? P_meth(K_tr, "get_position", 0) : nullptr;
    M_setRot    = K_tr ? P_meth(K_tr, "set_rotation", 1) : nullptr;
    M_getRot    = K_tr ? P_meth(K_tr, "get_rotation", 0) : nullptr;
    M_trKids    = K_tr ? P_meth(K_tr, "get_childCount", 0) : nullptr;
    M_trChild   = K_tr ? P_meth(K_tr, "GetChild", 1) : nullptr;
    M_trParent  = K_tr ? P_meth(K_tr, "get_parent", 0) : nullptr;
    M_camMain   = P_meth(K_cam, "get_main", 0);
    M_camAll    = P_meth(K_cam, "get_allCameras", 0);
    M_camGetFov = P_meth(K_cam, "get_fieldOfView", 0);
    M_camSetFov = P_meth(K_cam, "set_fieldOfView", 1);
    M_camW2VP   = P_meth(K_cam, "WorldToViewportPoint", 1);
    M_camPix    = P_meth(K_cam, "get_pixelRect", 0);
    {   // FIX (scn:-): SceneManager does not live in CoreModule on this build --
        // search EVERY assembly image for the class (screenshot showed scn:-).
        IL2Class* K_sm = nullptr; IL2Class* K_sc = nullptr;
        size_t na = 0; const void** asms2 = P_asm ? P_asm(g_domain, &na) : nullptr;
        for (size_t i = 0; asms2 && i < na; ++i) {
            IL2Image* im = P_img(asms2[i]); if (!im) continue;
            if (!K_sm) K_sm = P_cls(im, "UnityEngine.SceneManagement", "SceneManager");
            if (!K_sc) K_sc = P_cls(im, "UnityEngine.SceneManagement", "Scene");
            if (K_sm && K_sc) break;
        }
        M_getScene   = K_sm ? P_meth(K_sm, "get_activeScene", 0) : nullptr;
        M_sceneName  = K_sc ? P_meth(K_sc, "get_name", 0) : nullptr;
        dlog("scene: mgr=%d scn=%d", M_getScene ? 1 : 0, M_sceneName ? 1 : 0);
        if (M_getScene && M_sceneName) {   // seed immediately (no poster window)
            IL2Obj* sc0 = il2_call(M_getScene, nullptr, nullptr);
            if (sc0) { IL2Obj* sn0 = il2_call(M_sceneName, sc0, nullptr);
                       if (sn0) { std::string nm0 = rd_name((uintptr_t)sn0); if (!nm0.empty()) g_sceneName = nm0; } }
        }
    }
    M_find      = P_meth(K_obj, "FindObjectsOfType", 1);
    M_findBy    = P_meth(K_obj, "FindObjectsByType", 2);
    M_resFind   = K_res ? P_meth(K_res, "FindObjectsOfTypeAll", 1) : nullptr;
    dlog("meth: tr=%d pos=%d rot=%d find=%d findBy=%d cam=%d w2vp=%d resFind=%d",
         M_getTr ? 1 : 0, M_getPos ? 1 : 0, M_getRot ? 1 : 0,
         M_find ? 1 : 0, M_findBy ? 1 : 0, M_camMain ? 1 : 0, M_camW2VP ? 1 : 0, M_resFind ? 1 : 0);

    IL2Obj* cam = M_camMain ? il2_call(M_camMain, nullptr, nullptr) : nullptr;
    int all = 0;
    if (M_camAll) all = il2_len((IL2Array*)il2_call(M_camAll, nullptr, nullptr));
    dlog("cam: main=%d all=%d", cam ? 1 : 0, all);
    if (cam) {
        IL2Obj* ctr = M_getTr ? il2_call(M_getTr, cam, nullptr) : nullptr;
        if (ctr && M_getPos) {
            GVec3 cp = { 0, 0, 0 };
            g_rd((uintptr_t)il2_call(M_getPos, ctr, nullptr) + 0x10, &cp, sizeof(cp));
            float fov = 0;
            if (M_camGetFov) g_rd((uintptr_t)il2_call(M_camGetFov, cam, nullptr) + 0x10, &fov, sizeof(fov));
            if (g_nativeFov <= 0 && fov > 1) g_nativeFov = fov;
            dlog("campos: %.0f,%.0f,%.0f fov:%.0f", cp.x, cp.y, cp.z, fov);
            if (M_camPix) {   // aspect probe: if pixelRect != full screen, the game
                              // letterboxes and normalized W2VP coords need remapping
                IL2Obj* pr = il2_call(M_camPix, cam, nullptr);
                if (pr) { GVec3 r0{}; float r3 = 0; g_rd((uintptr_t)pr + 0x10, &r0, sizeof(r0)); g_rd((uintptr_t)pr + 0x10 + 12, &r3, 4);
                          dlog("pixrect: %.0f,%.0f %.0fx%.0f", r0.x, r0.y, r0.z, r3); }
            }
        }
    }

    g_objType = type_of(K_obj);
    if (!g_objType) dlog("type(obj): NULL");
    g_inited = true;
    g_state = 1;
    g_stage = "engine ready";
    dlog("engine: ready");
}

// build hero-candidate list from the current scene (only meaningful once the battle scene is loaded)
static void discover(void) {
    if (!g_inited) return;
    int cnt = 0;
    IL2Obj* arr = find_all(g_objType, &cnt);
    g_totalObjs = cnt;
    dlog("objects: %d enum:%d", cnt, g_enumMode);
    g_scans++;
    // intro/loading screen has only a handful of objects; wait for the battle scene (120+)
    if (cnt < 120 && g_scans < 15) {
        char b[64]; snprintf(b, sizeof(b), "loading %d", cnt); g_stage = b;
        return;
    }
    if (!arr || cnt <= 0) { g_stage = "FindObjectsOfType=0"; write_diag(); return; }

    std::map<IL2Class*, int> hist;
    int scan = cnt > 60000 ? 60000 : cnt;
    for (int i = 0; i < scan; ++i) {
        IL2Obj* o = il2_at((IL2Array*)arr, i);
        if (!o) continue;
        IL2Class* k = P_objcls ? P_objcls(o) : nullptr;
        if (k) hist[k]++;
    }

    struct Cand { int score; int dist; int count; IL2Class* k; };
    std::vector<Cand> cs;       // clean game classes
    std::vector<Cand> csLoose;  // fallback: only Unity internals removed

    // UNIT CLASSES BY FIELD: any class that has an hp field is a unit type. MLBB gives some
    // heroes their own class, so counting objects per class name is not enough.
    {
        g_unitClasses.clear();
        std::vector<std::pair<int, IL2Class*> > u;
        for (auto& e : hist) {
            IL2Class* k = e.first;
            if (e.second < 1 || e.second > 40) continue;
            std::string nm = cname(k);
            if (engine_base(nm) || junk_name(nm) || creep_name(nm)) continue;
            // FIX (unit classes: 0): do NOT require Component here -- the hero
            // logic class is a plain object; tr_of() reads its transform field.
            if (g_hpOff.find(k) == g_hpOff.end()) g_hpOff[k] = unit_field_off(k);
            if (g_maxOff.find(k) == g_maxOff.end()) g_maxOff[k] = unit_maxhp_off(k);
            if (g_nameOff.find(k) == g_nameOff.end()) g_nameOff[k] = unit_name_off(k);
            if (!g_hpOff[k]) continue;
            u.push_back(std::make_pair(e.second, k));
        }
        std::stable_sort(u.begin(), u.end(), [](const std::pair<int, IL2Class*>& a, const std::pair<int, IL2Class*>& b) {
            return a.first > b.first;
        });
        for (size_t i = 0; i < u.size() && i < 6; ++i) g_unitClasses.push_back(u[i].second);
        dlog("unit classes: %zu", g_unitClasses.size());
    }

    // VIEW classes: the models that put a hero on screen (skinned mesh / animator / *View)
    {
        g_rendCls.clear();
        for (auto& e : hist) {
            std::string nm = lower(cname(e.first));
            bool hit = nm.find("skinned") != std::string::npos ||
                       nm.find("skinmesh") != std::string::npos ||
                       nm.find("animator") != std::string::npos ||
                       nm.find("unitview") != std::string::npos ||
                       nm.find("heroview") != std::string::npos ||
                       nm.find("roleview") != std::string::npos ||
                       nm.find("actorview") != std::string::npos ||
                       nm.find("charaview") != std::string::npos;
            if (!hit) continue;
            if (e.second < 1 || e.second > 80) continue;
            g_rendCls.push_back(e.first);
            if (g_rendCls.size() >= 6) break;
        }
        dlog("view classes: %zu", g_rendCls.size());
    }
    for (auto& e : hist) {
        std::string nm = cname(e.first);
        int r0 = name_rank(nm);
        int maxc = (r0 >= 70) ? 400 : 120;   // hero-ish classes can have many instances
        if (e.second < 1 || e.second > maxc) continue;
        if (engine_base(nm)) continue;

        int sc = 0;
        int r = r0;
        if (r > 0) sc = r;
        else if (ci(nm, "character")) sc = 70;
        else if (ci(nm, "battle")) sc = 40;

        IL2Class* k = e.first;
        int fsc = 0;
        if (P_field) {
            if (P_field(k, "hp") || P_field(k, "Hp") || P_field(k, "HP") ||
                P_field(k, "health") || P_field(k, "HpValue") || P_field(k, "curHp")) fsc += 40;
            if (P_field(k, "name") || P_field(k, "playerName") ||
                P_field(k, "heroName") || P_field(k, "nickName")) fsc += 40;
            if (P_field(k, "team") || P_field(k, "camp") || P_field(k, "side") ||
                P_field(k, "teamId")) fsc += 20;
        }

        int dist = e.second > 10 ? e.second - 10 : 10 - e.second;
        Cand cd{ sc + fsc, dist, e.second, k };
        bool comp = !K_comp || is_component(k);   // must have a Transform to be drawable
        if (junk_name(nm) || !comp) csLoose.push_back(cd);
        else cs.push_back(cd);
    }
    if (cs.size() < 2) cs.insert(cs.end(), csLoose.begin(), csLoose.end());
    std::sort(cs.begin(), cs.end(), [](const Cand& a, const Cand& b) {
        if (a.score != b.score) return a.score > b.score;
        if (a.dist != b.dist) return a.dist < b.dist;
        return a.count > b.count;
    });

    g_cands.clear();
    g_candCount.clear();
    for (size_t i = 0; i < cs.size() && i < 60; ++i) {
        g_cands.push_back(cs[i].k);
        g_candCount.push_back(cs[i].count);
    }
    dlog("cands: %zu", g_cands.size());
    for (size_t i = 0; i < g_cands.size(); ++i)
        dlog(" #%zu n=%d %s", i, g_candCount[i], cname(g_cands[i]).c_str());

    // named-class pass: if a class name really looks like a hero/actor/unit, put it first
    refresh_named();
    if (g_namedPick >= 0 && g_namedPick < (int)g_namedCls.size()) {
        IL2Class* pk = g_namedCls[g_namedPick];
        int pcnt = g_namedCount[g_namedPick];
        if (pcnt > 0) {
            for (size_t i = 0; i < g_cands.size(); ++i)
                if (g_cands[i] == pk) { g_cands.erase(g_cands.begin() + i); g_candCount.erase(g_candCount.begin() + i); break; }
            g_cands.insert(g_cands.begin(), pk);
            g_candCount.insert(g_candCount.begin(), pcnt);
            g_confident = g_namedPickRank >= 70;
            dlog("PICK: %s n=%d", g_namedName[g_namedPick].c_str(), pcnt);
        }
    }

    if (g_cands.empty()) {
        if (g_scans < 25) { g_stage = "scanning"; return; }
        g_stage = "no hero class"; dlog("RESULT: no class"); write_diag(); return;
    }

    {   // FIX (hp/name dead): dump the REAL field names of the top classes so
        // the next screenshot tells us the exact hp/transform/name fields on
        // this build instead of guessing lists that may miss obfuscated names.
        auto dump_fields = [&](IL2Class* k, const char* tag) {
            if (!k || !P_fields || !P_fieldname || !P_foff) return;
            std::string s = tag; s += " "; s += cname(k); s += ":";
            void* it = nullptr; IL2Field* f = nullptr; int n = 0;
            while ((f = P_fields(k, &it)) != nullptr && n < 26) {
                const char* fn = P_fieldname(f);
                if (fn) { s += " "; s += fn; s += "@"; s += std::to_string((unsigned long long)P_foff(f)); }
                n++;
            }
            dlog("%s", s.c_str());
        };
        for (size_t i = 0; i < g_unitClasses.size() && i < 3; ++i) dump_fields(g_unitClasses[i], "UFLD");
        for (size_t i = 0; i < g_namedCls.size() && i < 2; ++i) dump_fields(g_namedCls[i], "NFLD");
        if (!g_cands.empty()) dump_fields(g_cands[0], "CFLD");
    }

    set_candidate(0);

    g_cands_ready = true;
    g_state = 2;
    g_stage = "READY";
    dlog("RESULT: ready (%s) hp=%zu max=%zu name=%zu",
         cname(g_heroCls).c_str(), O_hp, O_maxhp, O_name);
    write_diag();
}

// ---------------- frame ----------------
static GVec3 bx_vec(IL2Obj* o) {
    GVec3 v{};
    if (o) g_rd((uintptr_t)o + 0x10, &v, sizeof(v));
    return v;
}
static GQuat bx_quat(IL2Obj* o) {
    GQuat q{ 0, 0, 0, 1 };
    if (o) g_rd((uintptr_t)o + 0x10, &q, sizeof(q));
    return q;
}
static float bx_f(IL2Obj* o, float d) {
    float v = d;
    if (o) g_rd((uintptr_t)o + 0x10, &v, sizeof(v));
    return v;
}
static int bx_i32(IL2Obj* o, int d) {
    int v = d;
    if (o) g_rd((uintptr_t)o + 0x10, &v, sizeof(v));
    return v;
}
static std::string rd_name(uintptr_t str) {
    if (!str) return "";
    int len = g_get<int32_t>(str + 0x10);
    if (len <= 0 || len > 64) return "";
    std::string s((size_t)len, '?');
    for (int i = 0; i < len; ++i) {
        uint16_t c = g_get<uint16_t>(str + 0x14 + (uintptr_t)i * 2);
        if (c >= 32 && c < 127) s[i] = (char)c;
    }
    return s;
}

struct GHero { GVec3 feet, head; float hp; float dist; std::string name; bool vis; bool hok = false; float hnx, hny, fnx, fny;
               IL2Obj* srcTr = nullptr;
               int parts = 1;   // renderer parts in this cluster (hero >> creep)
               IL2Obj* srcObj = nullptr; uintptr_t hpOff = 0, nameOff = 0; float hpMax = 0; };
static std::vector<GHero> g_heroes;
static GVec3 g_campos;
static IL2Obj* g_camObj = nullptr;   // FIX (magnet): cached battle camera for per-draw reprojection
static GQuat g_camrot;
static float g_camfov = 90;
static bool g_camok = false;
static bool g_cmUnits = true;
static int g_objcount = 0, g_visCount = 0, g_validCount = 0, g_infrontCount = 0;
static int g_childUnits = 0;      // units found through the transform hierarchy (enemies included)
static std::vector<GHero> g_stratHeroes;  // FIX (lag): strategy results cached between throttled scans
static int g_strat = 0;           // which strategy is working (sticky = no jumping boxes)
static double g_stratT = 0;
static int g_scrW = 0, g_scrH = 0;
static CGFloat g_scale = 2;

// manual fallback (pixels, top-left origin)
static bool w2s(const GVec3& p, int w, int h, float& ox, float& oy) {
    if (!g_camok) return false;
    GQuat inv{ -g_camrot.x, -g_camrot.y, -g_camrot.z, g_camrot.w };
    GVec3 d{ p.x - g_campos.x, p.y - g_campos.y, p.z - g_campos.z };
    float tx = 2 * (inv.y * d.z - inv.z * d.y);
    float ty = 2 * (inv.z * d.x - inv.x * d.z);
    float tz = 2 * (inv.x * d.y - inv.y * d.x);
    float rx = d.x + inv.w * tx + (inv.y * tz - inv.z * ty);
    float ry = d.y + inv.w * ty + (inv.z * tx - inv.x * tz);
    float rz = d.z + inv.w * tz + (inv.x * ty - inv.y * tx);
    if (rz < 1.f) return false;
    float th = tanf(g_camfov * 3.14159265f / 180.f * 0.5f);
    float asp = (float)w / (float)h;
    ox = (rx / (rz * th * asp) * 0.5f + 0.5f) * w;
    oy = (0.5f - ry / (rz * th) * 0.5f) * h;
    return true;
}

// primary projection: game's own WorldToViewportPoint -> normalized 0..1, top-left origin
// Falls through to the local w2s on ANY doubt (null return, non-finite, insane coords),
// so one bad il2cpp read costs a frame of accuracy, never a missing box.
static bool project_pt(IL2Obj* cam, const GVec3& p, float& nx, float& ny, int sw, int sh) {
    if (M_camW2VP && cam) {
        GVec3 arg = p;
        void* a[1] = { &arg };
        IL2Obj* r = il2_call(M_camW2VP, cam, a);
        if (r) {
            GVec3 v{ 0, 0, 0 };
            if (g_rd((uintptr_t)r + 0x10, &v, sizeof(v)) &&
                std::isfinite(v.x) && std::isfinite(v.y) && std::isfinite(v.z) &&
                v.z > 0.05f && fabsf(v.x) < 8.f && fabsf(v.y) < 8.f) {
                nx = v.x; ny = 1.f - v.y;
                return true;
            }
        }
    }
    float ox, oy;
    if (w2s(p, sw, sh, ox, oy)) { nx = ox / (float)sw; ny = oy / (float)sh; return true; }
    return false;
}

// ---------------- stability layer ----------------
// Three separate things made the overlay jump on device:
//   1) a head that crossed the near plane killed the whole box  -> rebuild it from distance
//   2) W2VP was sampled fresh per draw with no history           -> per-identity EMA
//   3) duplicate boxes were culled by SCREEN DISTANCE            -> dedupe by identity
//   4) the cm/m scale flipped mid-frame at camY 50              -> sticky 1 Hz with hysteresis

// normalized screen height of a 2.2 m model at distMetres, from the live fov
static float head_norm_height(float distMetres) {
    float d = distMetres < 0.6f ? 0.6f : distMetres;
    float th = tanf(g_camfov * 3.14159265f / 180.f * 0.5f);
    if (!(th > 1e-3f)) th = 1e-3f;
    float h = 2.2f / (d * 2.f * th);
    return h > 1.2f ? 1.2f : h;
}

static void project_hero(IL2Obj* cam, GHero& g, int sw, int sh) {
    float fnx = 0, fny = 0, hnx = 0, hny = 0;
    const bool okf = project_pt(cam, g.feet, fnx, fny, sw, sh);
    if (!okf) return;
    bool okh = project_pt(cam, g.head, hnx, hny, sw, sh);
    if (okh && !(std::isfinite(hnx) && std::isfinite(hny))) okh = false;

    g.fnx = fnx; g.fny = fny;
    g_infrontCount++;

    if (!okh) {                       // head behind the near plane: derive it, keep the box
        hnx = fnx;
        hny = fny - head_norm_height(g.dist);
    }
    g.hnx = hnx; g.hny = hny;

    const float body = fny - hny;
    if (fnx > -0.15f && fnx < 1.15f && fny > -0.15f && fny < 1.15f &&
        body > 1e-4f && body < 1.5f) {
        g.vis = true; g_visCount++;
    }
}

// cm vs m: decided once per second with hysteresis, never mid-frame.
// The old hard test at camY 50 flipped 180cm->1.8m and /100->/1 on the same read,
// which resized every box and every distance readout at once.
static void units_scale_tick(void) {
    static double last = 0;
    const double now = CFAbsoluteTimeGetCurrent();
    if (now - last < 1.0) return;
    last = now;
    const float y = fabsf(g_campos.y);
    if (g_cmUnits) { if (y > 0.f && y < 30.f)  g_cmUnits = false; }
    else           { if (y > 75.f)             g_cmUnits = true;  }
}

// ---- per-identity screen stabiliser ----
// The draw path re-projects every hero every frame with a live W2VP call, so raw read
// noise lands directly on the box. One EMA per object identity, pruned by age.
// Dedupe is by identity too: the old screen-distance test dropped whichever of two
// adjacent enemies happened to sort later, which is why boxes blinked in teamfights.
struct SSmooth { float fnx, fny, hnx, hny;      // smoothed live
                 float gfnx, gfny, ghnx, ghny;  // last good, used by the hold
                 double seen; };
static std::map<uintptr_t, SSmooth> g_ssm;
static double g_ssmPrune = 0;

static uintptr_t hero_key(const GHero& g) {
    return (uintptr_t)(g.srcObj ? g.srcObj : g.srcTr);
}

static void smooth_screen(uintptr_t key, float& fnx, float& fny, float& hnx, float& hny) {
    if (!key) return;
    const double now = CFAbsoluteTimeGetCurrent();
    auto it = g_ssm.find(key);
    if (it == g_ssm.end()) {
        g_ssm[key] = SSmooth{ fnx, fny, hnx, hny, fnx, fny, hnx, hny, now };
    } else {
        const float k = 0.8f;                 // lower = smoother, higher = snappier
        // 0.5 lagged ~2 frames behind the model while strafing -- that reads as a
        // box that "follows" instead of being glued. 0.8 keeps the jitter filter
        // without the visible trail; the 300 ms hold below covers bad reads.
        it->second.fnx += (fnx - it->second.fnx) * k;
        it->second.fny += (fny - it->second.fny) * k;
        it->second.hnx += (hnx - it->second.hnx) * k;
        it->second.hny += (hny - it->second.hny) * k;
        it->second.seen = now;
        it->second.gfnx = it->second.fnx; it->second.gfny = it->second.fny;
        it->second.ghnx = it->second.hnx; it->second.ghny = it->second.hny;
        fnx = it->second.fnx; fny = it->second.fny;
        hnx = it->second.hnx; hny = it->second.hny;
    }
    if (now - g_ssmPrune > 2.0) {
        g_ssmPrune = now;
        for (auto i = g_ssm.begin(); i != g_ssm.end(); ) {
            if (now - i->second.seen > 2.0) i = g_ssm.erase(i);
            else ++i;
        }
        while (g_ssm.size() > 128) g_ssm.erase(g_ssm.begin());
    }
}

// A single failed projection used to delete the box for that frame -- mid-fight,
// right next to the target, that reads as the box blinking. Hold the last good
// screen position for 300 ms instead.
static bool screen_hold(uintptr_t key, float& fnx, float& fny, float& hnx, float& hny) {
    if (!key) return false;
    auto it = g_ssm.find(key);
    if (it == g_ssm.end()) return false;
    if (CFAbsoluteTimeGetCurrent() - it->second.seen > 0.30) return false;
    fnx = it->second.gfnx; fny = it->second.gfny;
    hnx = it->second.ghnx; hny = it->second.ghny;
    return true;
}

// ESP: enemy units from our own hero's transform chain. Nothing is kept between frames
// (no cached pointers -> no crash), only cheap Transform calls, no scene scan.
static int g_unitUp = -1;            // remembered parent level: a plain number, not a pointer
static std::string g_unitDiag;       // live "which parent holds the units" info

static int extra_units(IL2Obj* cam, IL2Obj* selfTr, std::vector<GHero>& out, int sw, int sh) {
    if (!cam || !selfTr || !M_trKids || !M_trChild || !M_trParent || !M_getPos) return 0;
    GVec3 selfPos = bx_vec(il2_call(M_getPos, selfTr, nullptr));
    if (selfPos.x == 0 && selfPos.y == 0 && selfPos.z == 0) { g_unitDiag = "self at 0"; return 0; }

    // ancestors - used only inside this call, re-read every frame
    IL2Obj* anc[12];
    int acc = 0;
    IL2Obj* cur = selfTr;
    for (int i = 0; i < 12; ++i) {
        IL2Obj* par = il2_call(M_trParent, cur, nullptr);
        if (!par) break;
        anc[acc++] = par;
        cur = par;
    }
    if (acc == 0) { g_unitDiag = "no parents"; return 0; }

    float heroH   = g_cmUnits ? 180.f : 1.8f;
    float nearY   = g_cmUnits ? 3000.f : 30.f;
    float selfTol = g_cmUnits ? 100.f : 1.f;
    float spreadMin = g_cmUnits ? 150.f : 1.5f;
    float farLim  = g_cmUnits ? 20000.f : 200.f;

    // try the level that worked last time first (keeps the boxes stable)
    int order[12], oc = 0;
    if (g_unitUp >= 0 && g_unitUp < acc) order[oc++] = g_unitUp;
    for (int i = 0; i < acc; ++i) if (i != g_unitUp) order[oc++] = i;

    g_unitDiag.clear();

    // pass 0: only containers where WE are one of the children (very safe)
    // pass 1: fallback - any small container whose children are spread out like units
    for (int pass = 0; pass < 2; ++pass) {
        for (int oi = 0; oi < oc; ++oi) {
            int up = order[oi];
            IL2Obj* root = anc[up];
            int cc = bx_i32(il2_call(M_trKids, root, nullptr), 0);
            int ccMax = (pass == 0) ? 80 : 40;
            if (cc < 2 || cc > ccMax) {
                if (pass == 0 && g_unitDiag.size() < 80) {
                    char b[32]; snprintf(b, sizeof(b), "L%d:c%d ", up, cc); g_unitDiag += b;
                }
                continue;
            }

            int anchor = 0;
            std::vector<GVec3> ps;
            for (int i = 0; i < cc; ++i) {
                int32_t idx = i;
                void* a[1] = { &idx };
                IL2Obj* ch = il2_call(M_trChild, root, a);
                if (!ch) continue;
                GVec3 p = bx_vec(il2_call(M_getPos, ch, nullptr));
                if (p.x == 0 && p.y == 0 && p.z == 0) continue;
                float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
                float d = sqrtf(dx * dx + dy * dy + dz * dz);
                if (d < selfTol) { anchor++; continue; }        // this child is us
                if (fabsf(dy) > nearY) continue;                 // far above / below our level
                if (sqrtf(dx * dx + dz * dz) > farLim) continue; // other side of the map
                bool dup = false;
                for (size_t j = 0; j < ps.size(); ++j) {
                    float ex = ps[j].x - p.x, ez = ps[j].z - p.z;
                    if (sqrtf(ex * ex + ez * ez) < selfTol) { dup = true; break; }
                }
                if (!dup) ps.push_back(p);
            }

            if (pass == 0 && g_unitDiag.size() < 80) {
                char b[40]; snprintf(b, sizeof(b), "L%d/c%d/a%d/u%zu ", up, cc, anchor, ps.size());
                g_unitDiag += b;
            }
            if (pass == 0 && anchor < 1) continue;      // our hero is not a child here
            if (ps.empty()) continue;

            float sp = 0;
            for (size_t i = 1; i < ps.size(); ++i) {
                float dx = ps[i].x - ps[0].x, dz = ps[i].z - ps[0].z;
                float d = sqrtf(dx * dx + dz * dz);
                if (d > sp) sp = d;
            }
            if (pass == 0) {
                if (ps.size() >= 2 && sp < spreadMin) continue;    // body parts / bones
            } else {
                if (ps.size() < 2 || sp < spreadMin) continue;
            }

            for (size_t i = 0; i < ps.size(); ++i) {
                GHero g;
                g.feet = ps[i];
                g.head = GVec3{ ps[i].x, ps[i].y + heroH, ps[i].z };
                g.hp = 100.f;
                g.name.clear();
                float dx = ps[i].x - g_campos.x, dy = ps[i].y - g_campos.y, dz = ps[i].z - g_campos.z;
                g.dist = sqrtf(dx * dx + dy * dy + dz * dz) / (g_cmUnits ? 100.f : 1.f);
                g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;
                project_hero(cam, g, sw, sh);
                out.push_back(g);
            }
            g_unitUp = up;
            char b[24]; snprintf(b, sizeof(b), "-> L%d OK", up);
            g_unitDiag = b;
            return (int)ps.size();
        }
    }
    return 0;
}

// Strategy 2: the real hero list found by CLASS NAME. A class that contains our own hero
// AND has several spread-out instances is the unit list (all heroes of both teams).
static IL2Class* g_unitCls = nullptr;      // class pointers are permanent - safe to remember
static double g_unitScanT = 0;

static int named_units(IL2Obj* cam, IL2Obj* selfTr, std::vector<GHero>& out, int sw, int sh) {
    if (!cam || !M_getTr || !M_getPos) return 0;
    if (!g_namedScanned) scan_named_classes();
    if (g_namedCls.empty()) { g_unitDiag = "no hero names"; return 0; }

    GVec3 selfPos{ 0, 0, 0 };
    bool haveSelf = false;
    if (selfTr) {
        GVec3 p = bx_vec(il2_call(M_getPos, selfTr, nullptr));
        if (!(p.x == 0 && p.y == 0 && p.z == 0)) { selfPos = p; haveSelf = true; }
    }

    double now = CFAbsoluteTimeGetCurrent();
    float anchorLim = g_cmUnits ? 400.f : 4.f;
    float spreadLim = g_cmUnits ? 500.f : 5.f;

    if (!g_unitCls || now - g_unitScanT > 6.0) {
        g_unitScanT = now;
        g_unitDiag.clear();
        IL2Class* best = nullptr;
        int bestN = 0;
        int maxi = (int)g_namedCls.size(); if (maxi > 12) maxi = 12;
        for (int i = 0; i < maxi; ++i) {
            int c2 = 0;
            IL2Obj* a2 = find_all(type_of(g_namedCls[i]), &c2);
            if (c2 < 2 || c2 > 24) continue;
            std::vector<GVec3> vp;
            bool anchor = false;
            int lim2 = c2 > 24 ? 24 : c2;
            for (int j = 0; j < lim2; ++j) {
                IL2Obj* o = il2_at((IL2Array*)a2, j);
                if (!o) continue;
                IL2Obj* tr = il2_call(M_getTr, o, nullptr);
                if (!tr) continue;
                GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
                if (p.x == 0 && p.y == 0 && p.z == 0) continue;
                vp.push_back(p);
                if (haveSelf) {
                    float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
                    if (sqrtf(dx * dx + dy * dy + dz * dz) < anchorLim) anchor = true;
                }
            }
            if (g_unitDiag.size() < 70) {
                char b[48];
                snprintf(b, sizeof(b), "%s%d%s ", g_namedName[i].c_str(), c2, anchor ? "a" : "");
                g_unitDiag += b;
            }
            if ((int)vp.size() < 2) continue;
            float sp = 0;
            for (size_t j = 1; j < vp.size(); ++j) {
                float dx = vp[j].x - vp[0].x, dz = vp[j].z - vp[0].z;
                float d = sqrtf(dx * dx + dz * dz);
                if (d > sp) sp = d;
            }
            if (sp < spreadLim) continue;     // logic objects sitting at one point
            if (!anchor) continue;            // our hero must be one of them
            if (c2 > bestN) { bestN = c2; best = g_namedCls[i]; }
        }
        g_unitCls = best;
    }
    if (!g_unitCls) return 0;

    int c2 = 0;
    IL2Obj* a2 = find_all(type_of(g_unitCls), &c2);
    if (c2 < 2) { g_unitCls = nullptr; return 0; }
    float heroH = g_cmUnits ? 180.f : 1.8f;
    int lim2 = c2 > 40 ? 40 : c2;
    int added = 0;
    for (int j = 0; j < lim2; ++j) {
        IL2Obj* o = il2_at((IL2Array*)a2, j);
        if (!o) continue;
        IL2Obj* tr = il2_call(M_getTr, o, nullptr);
        if (!tr) continue;
        GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
        if (p.x == 0 && p.y == 0 && p.z == 0) continue;
        if (creep_name(go_name(o))) continue;   // FIX: no jungle creeps via named path
        GHero g;
        g.feet = p;
        g.head = GVec3{ p.x, p.y + heroH, p.z };
        g.hp = 100.f;
        g.name.clear();
        float dx = p.x - g_campos.x, dy = p.y - g_campos.y, dz = p.z - g_campos.z;
        g.dist = sqrtf(dx * dx + dy * dy + dz * dz) / (g_cmUnits ? 100.f : 1.f);
        g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;
        project_hero(cam, g, sw, sh);
        out.push_back(g);
        added++;
    }
    if (added > 0) {
        char b[64];
        snprintf(b, sizeof(b), "cls %s n=%d", cname(g_unitCls).c_str(), added);
        g_unitDiag = b;
    }
    return added;
}

static float g_bandMed = 0.f;   // hero scale median (diag); declared before scale_band_filter

// FIX (creeps by size): heroes all ride at ONE model scale; lane creeps sit
// below it, lord/turtle-class monsters above it. Measure the median scale of
// everything this scan found and keep only the hero band around it -- no
// guessed constants, adapts to whatever the real hero scale is on device.
static int scale_band_filter(std::vector<GHero>& out, size_t start) {
    if (!M_getScale || out.size() <= start) return (int)(out.size() - start);
    std::vector<float> sc;
    for (size_t i = start; i < out.size(); ++i) {
        if (!out[i].srcTr) continue;
        GVec3 s = bx_vec(il2_call(M_getScale, out[i].srcTr, nullptr));
        if (s.y > 0.01f && s.y < 99.f) sc.push_back(s.y);
    }
    if (sc.size() < 3) return (int)(out.size() - start);
    std::sort(sc.begin(), sc.end());
    float med = sc[sc.size() / 2];
    g_bandMed = med;
    float lo = med * 0.78f, hi = med * 1.65f;
    std::vector<GHero> kept;
    for (size_t i = start; i < out.size(); ++i) {
        float sy = -1.f;
        if (out[i].srcTr) { GVec3 s = bx_vec(il2_call(M_getScale, out[i].srcTr, nullptr));
                            if (s.y > 0.01f && s.y < 99.f) sy = s.y; }
        if (sy > 0.f && (sy < lo || sy > hi)) continue;   // small creep / big monster
        kept.push_back(out[i]);
    }
    int keptN = (int)kept.size();
    out.erase(out.begin() + (long)start, out.end());
    out.insert(out.end(), kept.begin(), kept.end());
    return keptN;
}

// FIX (unit classes: 0 on device): hero LOGIC objects in this game are plain
// C# objects, not Components -- get_transform does not exist on them. Their
// model Transform sits in a field (transform/mTransform/view/model...).
// tr_of resolves either shape; field-only objects return the field pointer.
static IL2Obj* tr_of(IL2Obj* o, IL2Class* k) {
    if (!o) return nullptr;
    if (!K_comp || is_component(k)) { IL2Obj* t = M_getTr ? il2_call(M_getTr, o, nullptr) : nullptr; if (t) return t; }
    if (!P_field) return nullptr;
    const char* tn[] = { "transform", "mTransform", "viewTransform", "mView", "view", "model", "mModel", "rigTransform" };
    IL2Class* c = k;
    for (int g = 0; c && g < 6; ++g) {
        for (int i = 0; i < 8; ++i) {
            IL2Field* f = P_field(c, tn[i]);
            if (!f) continue;
            uintptr_t off = P_foff(f);
            if (!off) continue;
            IL2Obj* p = (IL2Obj*)g_get<uintptr_t>((uintptr_t)o + off);
            if (!p) continue;
            std::string cn = P_objcls ? cname(P_objcls(p)) : std::string();
            if (ci(cn, "transform")) return p;
        }
        if (!P_parent) break; c = P_parent(c);
    }
    return nullptr;
}

// Strategy 3: every object whose class has an hp field is a unit (heroes, mostly).
// This works even when each hero has its own class (so no "n=10 class" exists).
static int field_units(IL2Obj* cam, const GVec3& selfPos, bool haveSelf,
                       std::vector<GHero>& out, int sw, int sh, bool skipMoveGate = false) {
    if (!cam || g_unitClasses.empty() || !M_getTr || !M_getPos) return 0;
    size_t outStartF = out.size();
    float heroH = g_cmUnits ? 180.f : 1.8f;
    float selfTol = g_cmUnits ? 120.f : 1.2f;
    int added = 0;
    std::vector<GVec3> seen;
    for (size_t ci = 0; ci < g_unitClasses.size(); ++ci) {
        IL2Class* k = g_unitClasses[ci];
        if (creep_name(cname(k))) continue;   // FIX (ESP): creep classes never queue units
        uintptr_t off = g_hpOff.count(k) ? g_hpOff[k] : 0;
        if (!off) continue;
        int c2 = 0;
        IL2Obj* a2 = find_all(type_of(k), &c2);
        if (c2 <= 0) continue;
        int lim = c2 > 30 ? 30 : c2;
        for (int j = 0; j < lim; ++j) {
            IL2Obj* o = il2_at((IL2Array*)a2, j);
            if (!o) continue;
            float hp = rd_hp_at((IL2Obj*)o, off);
            if (!(hp > 0.f) || hp > 1.0e7f) continue;
            IL2Obj* tr = tr_of((IL2Obj*)o, k);
            if (!tr) continue;
            GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
            if (p.x == 0 && p.y == 0 && p.z == 0) continue;
            if (creep_name(go_name(o))) continue;   // FIX: jungle creeps have hp too
            if (!skipMoveGate) {   // movement gate (own map; enrichment pass skips it)
                static std::map<void*, GVec3> s_fPos; static std::map<void*, float> s_fMov;
                auto itm = s_fPos.find((void*)o); float mv = 0.f;
                if (itm != s_fPos.end()) { float a=p.x-itm->second.x, b=p.y-itm->second.y, c=p.z-itm->second.z; mv = sqrtf(a*a+b*b+c*c); }
                float tel = g_cmUnits ? 5000.f : 50.f;
                if (mv > 0.0001f && mv < tel) s_fMov[(void*)o] += mv;
                s_fPos[(void*)o] = p;
                if (s_fMov[(void*)o] < (g_cmUnits ? 30.f : 0.3f)) continue;
            }
            if (haveSelf) {
                float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
                if (sqrtf(dx * dx + dy * dy + dz * dz) < selfTol) continue;   // us
            }
            bool dup = false;
            for (size_t s = 0; s < seen.size(); ++s) {
                float ex = seen[s].x - p.x, ez = seen[s].z - p.z;
                if (sqrtf(ex * ex + ez * ez) < selfTol) { dup = true; break; }
            }
            if (dup) continue;
            seen.push_back(p);

            GHero g;
            g.feet = p;
            g.head = GVec3{ p.x, p.y + heroH, p.z };
            g.hp = hp;
            g.srcObj = (IL2Obj*)o; g.hpOff = off;   // FIX (hp/name ESP): live-read anchors
            { uintptr_t noff = g_nameOff.count(k) ? g_nameOff[k] : 0;
              g.nameOff = noff;
              g.name = noff ? rd_name(g_get<uintptr_t>((uintptr_t)o + noff)) : std::string(); }
            { uintptr_t moff = g_maxOff.count(k) ? g_maxOff[k] : 0;
              g.hpMax = moff ? rd_hp_at((IL2Obj*)o, moff) : 0.f; }
            float dx = p.x - g_campos.x, dy = p.y - g_campos.y, dz = p.z - g_campos.z;
            g.dist = sqrtf(dx * dx + dy * dy + dz * dz) / (g_cmUnits ? 100.f : 1.f);
            g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;
            project_hero(cam, g, sw, sh);
            g.srcTr = tr;   // FIX (magnet): live-read anchor
            out.push_back(g);
            added++;
        }
    }
    (void)outStartF;   // scale-band REMOVED: in classic the median lands on
                       // minion scale and heroes fall outside the band
    if (added > 0) {
        char b[48];
        snprintf(b, sizeof(b), "F%zu u%d", g_unitClasses.size(), added);
        g_unitDiag = b;
    }
    return added;
}

// Strategy 4: units MOVE. Scan every live object, and keep the ones that keep moving while
// staying on our ground level - that is exactly what heroes do (UI/managers never move).
// Fresh object list every frame (no cached object pointers) => safe.
static std::map<void*, GVec3> g_unitPos;
static std::map<void*, float> g_unitMoved;

static int moving_units(IL2Obj* cam, const GVec3& selfPos, bool haveSelf,
                        std::vector<GHero>& out, int sw, int sh) {
    if (!cam || !M_getTr || !M_getPos) return 0;
    int cnt = 0;
    IL2Obj* arr = find_all(g_objType, &cnt);
    if (cnt <= 0) return 0;

    float heroH  = g_cmUnits ? 180.f : 1.8f;
    float tolSelf = g_cmUnits ? 150.f : 1.5f;
    float nearY   = g_cmUnits ? 300.f : 3.f;      // heroes stand on the ground
    float maxXZ   = g_cmUnits ? 6000.f : 60.f;
    float needMove = g_cmUnits ? 40.f : 0.4f;

    static int cursor = 0;
    int win = cnt > 2000 ? 1500 : cnt;             // rotate over big scenes (training)
    int start = cnt > 2000 ? cursor : 0;

    int added = 0;
    std::vector<GVec3> seen;
    for (int n = 0; n < win && added < 20; ++n) {
        int i = cnt > 2000 ? (start + n) % cnt : n;
        IL2Obj* o = il2_at((IL2Array*)arr, i);
        if (!o) continue;
        IL2Class* k = P_objcls ? P_objcls(o) : nullptr;
        if (!k) continue;
        std::string nm = cname(k);
        if (engine_base(nm) || creep_name(nm)) continue;   // FIX (ESP): no creeps
        if (K_comp && !is_component(k)) continue;
        IL2Obj* tr = il2_call(M_getTr, o, nullptr);
        if (!tr) continue;
        GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
        if (p.x == 0 && p.y == 0 && p.z == 0) continue;

        auto it = g_unitPos.find((void*)o);
        if (it != g_unitPos.end()) {
            float dx = p.x - it->second.x, dy = p.y - it->second.y, dz = p.z - it->second.z;
            float d = sqrtf(dx * dx + dy * dy + dz * dz);
            float tel = g_cmUnits ? 5000.f : 50.f;
            if (d > 0.0001f && d < tel) g_unitMoved[(void*)o] += d;
        }
        g_unitPos[(void*)o] = p;

        if (g_unitMoved[(void*)o] < needMove) continue;
        if (haveSelf) {
            float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
            if (fabsf(dy) > nearY) continue;                    // projectiles / effects
            if (sqrtf(dx * dx + dz * dz) > maxXZ) continue;     // far side of the map
            if (sqrtf(dx * dx + dy * dy + dz * dz) < tolSelf) continue;   // us
        }
        bool dup = false;
        for (size_t s = 0; s < seen.size(); ++s) {
            float ex = seen[s].x - p.x, ez = seen[s].z - p.z;
            if (sqrtf(ex * ex + ez * ez) < tolSelf) { dup = true; break; }
        }
        if (dup) continue;
        seen.push_back(p);

        GHero g;
        g.feet = p;
        g.head = GVec3{ p.x, p.y + heroH, p.z };
        g.hp = 100.f;
        g.name.clear();
        float dx = p.x - g_campos.x, dy = p.y - g_campos.y, dz = p.z - g_campos.z;
        g.dist = sqrtf(dx * dx + dy * dy + dz * dz) / (g_cmUnits ? 100.f : 1.f);
        g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;
        project_hero(cam, g, sw, sh);
        out.push_back(g);
        added++;
    }
    if (cnt > 2000) cursor = (start + win) % cnt;
    if (added > 0) {
        char b[32];
        snprintf(b, sizeof(b), "M%d/%d", added, cnt);
        g_unitDiag = b;
    }
    return added;
}

// Strategy 6 (BEST): the class FAMILY of our own hero.
// Every hero class in this game derives from the same base class. We group all live objects by
// their ancestor at level L and keep the group that
//    * has 2..30 objects
//    * contains one object AT OUR OWN POSITION (anchor)  <- proves it is the unit/hero family
//    * those objects are spread over the map
// Only class pointers are remembered (they live as long as the app) - no object pointer is ever
// cached, so the game cannot crash from this.
static IL2Class* g_grpBase = nullptr;
static int        g_grpLvl  = 0;
static double     g_grpT    = 0;
static std::map<IL2Class*, unsigned char> g_grpMemo;
static std::string g_grpName = "-";

static IL2Class* cls_up(IL2Class* k, int lvl) {
    IL2Class* c = k;
    for (int i = 0; i < lvl; ++i) {
        if (!c || !P_parent) return nullptr;
        c = P_parent(c);
    }
    return c;
}

static int group_units(IL2Obj* cam, const GVec3& selfPos, bool haveSelf,
                       std::vector<GHero>& out, int sw, int sh) {
    if (!cam || !M_getTr || !M_getPos || !P_parent || !P_objcls || !g_objType) return 0;
    int cnt = 0;
    IL2Obj* arr = find_all(g_objType, &cnt);
    if (cnt <= 0) return 0;

    double now = CFAbsoluteTimeGetCurrent();
    if (now - g_grpT > 20.0) {
        g_grpT = now;
        g_grpBase = nullptr; g_grpLvl = 0; g_grpName = "-";
        g_grpMemo.clear();

        // FIX (ESP): stride-sample the WHOLE object array. The old first-5000 slice
        // could exclude our own hero entirely, so the anchor test failed every scan
        // and group_units returned 0 forever while drone (no scan) kept working.
        int scan = cnt > 8000 ? 8000 : cnt;
        int stride = cnt > scan ? (cnt + scan - 1) / scan : 1;
        std::vector<IL2Class*> kk;
        std::vector<GVec3> pp;
        kk.reserve(scan); pp.reserve(scan);
        for (int i = 0; i < cnt; i += stride) {
            IL2Obj* o = il2_at((IL2Array*)arr, i);
            if (!o) continue;
            IL2Class* k = P_objcls(o);
            if (!k) continue;
            if (creep_name(cname(k))) continue;   // FIX (ESP): keep creeps out of the family sample
            if (K_comp && !is_component(k)) continue;   // ONLY components have a Transform
            IL2Obj* tr = il2_call(M_getTr, o, nullptr);
            if (!tr) continue;
            GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
            if (p.x == 0 && p.y == 0 && p.z == 0) continue;
            kk.push_back(k); pp.push_back(p);
        }

        float anchorLim = g_cmUnits ? 400.f : 4.f;
        float spreadLim = g_cmUnits ? 200.f : 2.f;
        for (int lvl = 1; lvl <= 6 && !g_grpBase; ++lvl) {
            std::map<IL2Class*, std::vector<int> > g;
            for (size_t i = 0; i < kk.size(); ++i) {
                IL2Class* b = cls_up(kk[i], lvl);
                if (!b) continue;
                g[b].push_back((int)i);
            }
            int bestN = 0; IL2Class* bestBase = nullptr;
            for (auto& e : g) {
                int sz = (int)e.second.size();
                if (sz < 2 || sz > 30) continue;
                bool anchor = false;
                float spread = 0.f;
                const GVec3& p0 = pp[e.second[0]];
                for (size_t j = 0; j < e.second.size(); ++j) {
                    const GVec3& p = pp[e.second[j]];
                    if (haveSelf) {
                        float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
                        if (sqrtf(dx * dx + dy * dy + dz * dz) < anchorLim) anchor = true;
                    }
                    float sx = p.x - p0.x, szd = p.z - p0.z;
                    float d = sqrtf(sx * sx + szd * szd);
                    if (d > spread) spread = d;
                }
                if (!anchor) continue;
                if (spread < spreadLim) continue;
                if (sz > bestN) { bestN = sz; bestBase = e.first; }
            }
            if (bestBase) {
                g_grpBase = bestBase; g_grpLvl = lvl;
                g_grpName = cname(bestBase);
            }
        }
        g_grpMemo.clear();
    }

    if (!g_grpBase || g_grpLvl <= 0) return 0;

    float heroH   = g_cmUnits ? 180.f : 1.8f;
    float tolSelf = g_cmUnits ? 150.f : 1.5f;
    float maxD    = g_cmUnits ? 15000.f : 150.f;
    int added = 0;
    std::vector<GVec3> seen;
    for (int i = 0; i < cnt && added < 30; ++i) {
        IL2Obj* o = il2_at((IL2Array*)arr, i);
        if (!o) continue;
        IL2Class* k = P_objcls(o);
        if (!k) continue;
        int mem;
        auto it = g_grpMemo.find(k);
        if (it == g_grpMemo.end()) {
            mem = (cls_up(k, g_grpLvl) == g_grpBase) ? 1 : 0;
            if (mem && K_comp && !is_component(k)) mem = 0;   // no Transform => would crash
            g_grpMemo[k] = (unsigned char)mem;
        } else mem = it->second;
        if (!mem) continue;
        if (creep_name(cname(k))) continue;   // FIX (ESP): no boxes/lines on creeps
        IL2Obj* tr = il2_call(M_getTr, o, nullptr);
        if (!tr) continue;
        GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
        if (p.x == 0 && p.y == 0 && p.z == 0) continue;
        if (creep_name(go_name(o))) continue;   // FIX: no jungle creeps via group path
        if (fabsf(p.x) > 1.0e6f || fabsf(p.y) > 1.0e6f || fabsf(p.z) > 1.0e6f) continue;
        bool dup = false;
        for (size_t s = 0; s < seen.size(); ++s) {
            float ex2 = seen[s].x - p.x, ez2 = seen[s].z - p.z;
            if (sqrtf(ex2 * ex2 + ez2 * ez2) < tolSelf) { dup = true; break; }
        }
        if (dup) continue;
        if (haveSelf) {
            float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
            float d = sqrtf(dx * dx + dy * dy + dz * dz);
            if (d < tolSelf) continue;                 // that is us
            if (d > maxD) continue;                    // other side of the map
        }
        seen.push_back(p);

        GHero g;
        g.feet = p;
        g.head = GVec3{ p.x, p.y + heroH, p.z };
        g.hp = 100.f;
        g.name.clear();
        float dx = p.x - g_campos.x, dy = p.y - g_campos.y, dz = p.z - g_campos.z;
        g.dist = sqrtf(dx * dx + dy * dy + dz * dz) / (g_cmUnits ? 100.f : 1.f);
        g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;
        project_hero(cam, g, sw, sh);
        out.push_back(g);
        added++;
    }
    if (added > 0) {
        char b[80];
        snprintf(b, sizeof(b), "G%d L%d %s", added, g_grpLvl, g_grpName.c_str());
        g_unitDiag = b;
    }
    return added;
}

// Strategy 5b: hero MODELS found by class name (skinned / animator / *View classes).
static int view_units(IL2Obj* cam, const GVec3& selfPos, bool haveSelf,
                      std::vector<GHero>& out, int sw, int sh) {
    if (!cam || g_rendCls.empty() || !M_getTr || !M_getPos) return 0;
    float heroH   = g_cmUnits ? 180.f : 1.8f;
    float tolSelf = g_cmUnits ? 150.f : 1.5f;
    float nearY   = g_cmUnits ? 800.f : 8.f;
    float maxXZ   = g_cmUnits ? 8000.f : 80.f;
    int added = 0;
    std::vector<GVec3> seen;
    for (size_t ci = 0; ci < g_rendCls.size(); ++ci) {
        if (K_comp && !is_component(g_rendCls[ci])) continue;   // no Transform => would crash
        int c = 0;
        IL2Obj* a = find_all(type_of(g_rendCls[ci]), &c);
        if (c <= 0) continue;
        if (c > 60) c = 60;
        for (int i = 0; i < c && added < 20; ++i) {
            IL2Obj* o = il2_at((IL2Array*)a, i);
            if (!o) continue;
            IL2Obj* tr = il2_call(M_getTr, o, nullptr);
            if (!tr) continue;
            GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
            if (p.x == 0 && p.y == 0 && p.z == 0) continue;
            if (creep_name(go_name(o)) || creep_name(cname(a ? P_objcls(o) : nullptr))) continue;   // FIX (ESP): no creeps
            // scale gate removed (see renderer note): probe-only.
            if (haveSelf) {
                float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
                if (sqrtf(dx * dx + dy * dy + dz * dz) < tolSelf) continue;      // us
                if (fabsf(dy) > nearY) continue;
                if (sqrtf(dx * dx + dz * dz) > maxXZ) continue;
            }
            bool dup = false;
            for (size_t s = 0; s < seen.size(); ++s) {
                float ex = seen[s].x - p.x, ez = seen[s].z - p.z;
                if (sqrtf(ex * ex + ez * ez) < tolSelf) { dup = true; break; }
            }
            if (dup) continue;
            seen.push_back(p);

            GHero g;
            g.feet = p;
            g.head = GVec3{ p.x, p.y + heroH, p.z };
            g.hp = 100.f;
            g.name.clear();
            float dx = p.x - g_campos.x, dy = p.y - g_campos.y, dz = p.z - g_campos.z;
            g.dist = sqrtf(dx * dx + dy * dy + dz * dz) / (g_cmUnits ? 100.f : 1.f);
            g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;
            project_hero(cam, g, sw, sh);
            out.push_back(g);
            added++;
        }
    }
    if (added > 0) {
        char b[40]; snprintf(b, sizeof(b), "V%zu u%d", g_rendCls.size(), added);
        g_unitDiag = b;
    }
    return added;
}

static std::map<void*, GVec3> g_rendPos;
static std::map<void*, float> g_rendMoved;
static float g_rendSMin = 9.f, g_rendSMax = 0.f;   // scale probe (logged in diag)
static std::string g_rendNames;                    // accepted GameObject names (diag)

// Strategy 5: RENDERERS. An enemy hero cannot be drawn on screen without a skinned mesh,
// so every hero model in the scene is found through SkinnedMeshRenderer instances.
static int renderer_units(IL2Obj* cam, const GVec3& selfPos, bool haveSelf,
                          std::vector<GHero>& out, int sw, int sh) {
    if (!cam || !M_getTr || !M_getPos) return 0;
    IL2Class* k = K_skinned;
    if (!k) return 0;
    g_rendSMin = 9.f; g_rendSMax = 0.f; g_rendNames.clear();
    size_t outStartR = out.size();
    std::vector<int> clOfSeen;   // seen-cluster index -> index into out
    int c = 0;
    IL2Obj* a = find_all(type_of(k), &c);
    if (c <= 0) return 0;
    // FIX (ESP): each hero has MANY skinned parts (body/hair/weapon/cape...).
    // The old cap of 60 enumerated only the first few heroes in scene order --
    // enemies past 60 simply never existed. 400 raw parts dedup (below) to the
    // ~10 real heroes of both teams, including the ones we want boxes on.
    if (c > 800) c = 800;   // FIX (classic): first-400 in a 24k-object scene can
                            // be all lane clutter; heroes may sit past the cap

    float heroH  = g_cmUnits ? 180.f : 1.8f;
    float tolSelf = g_cmUnits ? 70.f : 0.7f;   // FIX (classic lane): tight cluster
    float nearY   = g_cmUnits ? 600.f : 6.f;   // radius so a hero standing inside
                                               // a minion wave is not deduped away
    int added = 0;
    std::vector<GVec3> seen;
    for (int i = 0; i < c; ++i) {
        IL2Obj* o = il2_at((IL2Array*)a, i);
        if (!o) continue;
        IL2Obj* tr = il2_call(M_getTr, o, nullptr);
        if (!tr) continue;
        GVec3 p = bx_vec(il2_call(M_getPos, tr, nullptr));
        if (p.x == 0 && p.y == 0 && p.z == 0) continue;
        if (haveSelf) {
            float dx = p.x - selfPos.x, dy = p.y - selfPos.y, dz = p.z - selfPos.z;
            if (sqrtf(dx * dx + dy * dy + dz * dz) < tolSelf) continue;   // us
            if (fabsf(dy) > nearY) continue;                              // sky / background props
        }
        int dupIdx = -1;
        for (size_t s = 0; s < seen.size(); ++s) {
            float ex = seen[s].x - p.x, ez = seen[s].z - p.z;
            if (sqrtf(ex * ex + ez * ez) < tolSelf) { dupIdx = (int)s; break; }
        }
        if (dupIdx >= 0) {
            // FIX (step1 creeps): count every part landing in this cluster.
            // Heroes are built from MANY skinned parts; creeps/minions from
            // 1-2. Post-loop filter keeps only clusters with parts >= 4.
            if (dupIdx < (int)clOfSeen.size()) {
                int oi = clOfSeen[dupIdx];
                if (oi >= 0 && oi < (int)out.size()) out[oi].parts++;
            }
            continue;
        }
        // FIX (lag+delay): the two-invoke GameObject-name read, the movement
        // bookkeeping and the scale probe now run ONLY for parts that survive
        // the cheap distance/dedup filters -- most of the 400 raw parts are
        // body pieces of already-seen heroes and never reach here.
        if (creep_name(go_name(o))) continue;   // FIX (ESP): no boxes/lines on creeps
        {   // FIX (training): units that have NEVER moved (AI-off bots standing
            // at spawn, lobby showroom models) get no box. Once a unit has truly
            // moved -- match heroes, AI-on bots -- it stays tracked.
            auto itm = g_rendPos.find((void*)o);
            float mv = 0.f;
            if (itm != g_rendPos.end()) {
                float mdx = p.x - itm->second.x, mdy = p.y - itm->second.y, mdz = p.z - itm->second.z;
                mv = sqrtf(mdx * mdx + mdy * mdy + mdz * mdz);
            }
            float tel = g_cmUnits ? 5000.f : 50.f;
            if (mv > 0.0001f && mv < tel) g_rendMoved[(void*)o] += mv;
            g_rendPos[(void*)o] = p;
            if (g_rendMoved[(void*)o] < (g_cmUnits ? 30.f : 0.3f)) continue;
        }
        if (M_getScale) {   // scale probe + gate (creep-size tell)
            GVec3 sc = bx_vec(il2_call(M_getScale, tr, nullptr));
            if (sc.y > 0.01f && sc.y < 99.f) {
                if (sc.y < g_rendSMin) g_rendSMin = sc.y;
                if (sc.y > g_rendSMax) g_rendSMax = sc.y;
                // NOTE: scale GATE removed -- on device it zeroed the renderer
                // path (diag R0) because hero/humanoid scales in this build sit
                // outside the guessed band. Probe stays: diag sMIN-MAX shows the
                // true ranges, and the creep filter is name+movement based.
            }
        }
        seen.push_back(p);

        GHero g;
        g.feet = p;
        g.head = GVec3{ p.x, p.y + heroH, p.z };
        g.hp = 100.f;
        {   // FIX (Name ESP): model GameObject name IS the hero/skin name on
            // this build -- strip path + "(Clone)" and use it as the label.
            std::string gn = go_name(o);
            size_t sl = gn.rfind('/');
            if (sl != std::string::npos) gn = gn.substr(sl + 1);
            size_t cp = gn.find(" (Clone)"); if (cp != std::string::npos) gn = gn.substr(0, cp);
            cp = gn.find("(Clone)"); if (cp != std::string::npos) gn = gn.substr(0, cp);
            g.name = gn;
            if (!gn.empty() && g_rendNames.find(gn) == std::string::npos && g_rendNames.size() < 110) {
                if (!g_rendNames.empty()) g_rendNames += ",";
                g_rendNames += gn;
            }
        }
        float dx = p.x - g_campos.x, dy = p.y - g_campos.y, dz = p.z - g_campos.z;
        g.dist = sqrtf(dx * dx + dy * dy + dz * dz) / (g_cmUnits ? 100.f : 1.f);
        g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;
        project_hero(cam, g, sw, sh);
        g.srcTr = tr;   // FIX (magnet): live-read anchor for per-draw reprojection
        clOfSeen.push_back((int)out.size());
        out.push_back(g);
        added++;
        if (added >= 14) break;   // FIX (classic): 10 heroes + margin, stop early
    }
    (void)outStartR;   // scale-band REMOVED (see field note): heroes must never
                       // be filtered by a guessed band; probe/med stay in diag
    {   // FIX (step1 creeps): drop clusters built from <4 parts (creeps/minions)
        size_t w = outStartR;
        for (size_t i = outStartR; i < out.size(); ++i) {
            // a hero already on screen stays on screen: occlusion culls model parts
            // and can drop the count below 4, which used to blink the box out in a
            // close fight where the target is partly out of frame
            const bool tracked = out[i].srcTr && g_ssm.count((uintptr_t)out[i].srcTr) > 0;
            if (out[i].parts >= 4 || tracked) out[w++] = out[i];
        }
        added = (int)(w - outStartR);
        out.resize(w);
    }
    if (added > 0) {
        char b[200]; snprintf(b, sizeof(b), "R%d/%d s%.2f-%.2f med%.2f [%s]", added, c, g_rendSMin > g_rendSMax ? 0.f : g_rendSMin, g_rendSMax, g_bandMed, g_rendNames.c_str());
        g_unitDiag = b;
    }
    return added;
}

static bool look_quat(const GVec3& from, const GVec3& to, GQuat& o) {
    float dx = to.x - from.x, dy = to.y - from.y, dz = to.z - from.z;
    float L = sqrtf(dx * dx + dy * dy + dz * dz);
    if (L < 1e-4f) return false;
    float fx = dx / L, fy = dy / L, fz = dz / L;
    float rx = fz, rz = -fx, rl = sqrtf(rx * rx + rz * rz);
    if (rl < 1e-4f) { rx = 1; rz = 0; rl = 1; }
    rx /= rl; rz /= rl;
    float ry = 0;
    float ux = fy * rz - fz * ry, uy = fz * rx - fx * rz, uz = fx * ry - fy * rx;
    float m00 = rx, m01 = ux, m02 = fx;
    float m10 = ry, m11 = uy, m12 = fy;
    float m20 = rz, m21 = uz, m22 = fz;
    float tr = m00 + m11 + m22;
    if (tr > 0) { float s = sqrtf(tr + 1.f) * 2.f; o.w = .25f * s; o.x = (m21 - m12) / s; o.y = (m02 - m20) / s; o.z = (m10 - m01) / s; }
    else if (m00 > m11 && m00 > m22) { float s = sqrtf(1.f + m00 - m11 - m22) * 2.f; o.w = (m21 - m12) / s; o.x = .25f * s; o.y = (m01 + m10) / s; o.z = (m02 + m20) / s; }
    else if (m11 > m22) { float s = sqrtf(1.f + m11 - m00 - m22) * 2.f; o.w = (m02 - m20) / s; o.x = (m01 + m10) / s; o.y = .25f * s; o.z = (m12 + m21) / s; }
    else { float s = sqrtf(1.f + m22 - m00 - m11) * 2.f; o.w = (m10 - m01) / s; o.x = (m02 + m20) / s; o.y = (m12 + m21) / s; o.z = .25f * s; }
    return true;
}

static void gm_frame(void) {
    bool espOn   = pref("TIFFANY_esp_enable", false);
    bool aimOn   = pref("TIFFANY_aim_enable", false);
    bool droneOn = pref("TIFFANY_drone_enable", false);
    float zoom   = preff("TIFFANY_drone_zoom", 1.6f);
    float aimFov = preff("TIFFANY_aim_fov", 120.f);

    int sw = g_scrW, sh = g_scrH;
    if (sw <= 0 || sh <= 0) {
        CGRect nb = [UIScreen mainScreen].nativeBounds;
        sw = (int)nb.size.width; sh = (int)nb.size.height;
        if (sw <= 0 || sh <= 0) { sw = 1170; sh = 2532; }
    }

    IL2Obj* cam = M_camMain ? il2_call(M_camMain, nullptr, nullptr) : nullptr;
    if (!cam && M_camAll) {
        IL2Array* a = (IL2Array*)il2_call(M_camAll, nullptr, nullptr);
        if (il2_len(a) > 0) cam = il2_at(a, 0);
    }
    g_camObj = cam;
    IL2Obj* ctr = (cam && M_getTr) ? il2_call(M_getTr, cam, nullptr) : nullptr;
    if (ctr) {
        g_campos = bx_vec(M_getPos ? il2_call(M_getPos, ctr, nullptr) : nullptr);
        g_camrot = bx_quat(M_getRot ? il2_call(M_getRot, ctr, nullptr) : nullptr);
        float cur = bx_f(M_camGetFov ? il2_call(M_camGetFov, cam, nullptr) : nullptr, 90.f);

        if (droneOn && (fabsf(g_campos.y) >= 5.f || battle_now())) {
            // FIX (glitch): drone FOV is never applied to splash/lobby cameras
            // (their campos.y ~1) -- only the battle camera gets zoomed.
            // FIX (aspect): never recapture while drone is ON. The old chase-recapture
            // locked the mid-animation FOV (video showed nf:30) and then multiplied
            // from that wrong base, so even DEFAULT zoom (1.6x = identity) stretched.
            // FIX (drone aspect OFF broken): never capture native while drone
            // is ON -- capturing a menu/low FOV here then "restores" it on
            // toggle-off and the default camera stays stretched forever.
            // Unknown native => factor 1 (no zoom applied at all) until the
            // stable-capture path (drone OFF) has locked a real native FOV.
            float factor = 1.f;
            float baseFov = g_nativeFov > 0.f ? g_nativeFov : cur;
            if (g_nativeFov > 0.f) {
                factor = zoom / 1.6f;
                if (factor < 0.35f) factor = 0.35f;
                if (factor > 2.5f) factor = 2.5f;
            }
            float f = baseFov * factor;
            if (f < 20) f = 20;
            if (f > 140) f = 140;
            if (M_camSetFov) { void* a[1] = { &f }; il2_call(M_camSetFov, cam, a); }
            g_camfov = f;
            g_lastApplied = f;
        } else {
            if (g_prevDrone && g_nativeFov > 0) {
                float f = g_nativeFov;
                if (fabsf(cur - f) > 0.5f && M_camSetFov) {
                    void* a[1] = { &f };
                    il2_call(M_camSetFov, cam, a);
                }
                g_camfov = f;
            } else {
                g_camfov = cur;
                // FIX (aspect): capture native only from a STABLE reading (3 frames
                // within 0.05deg). Loading/cinematic FOV ramps poisoned nf before.
                static float s_lastRaw = -1.f; static int s_same = 0;
                if (fabsf(cur - s_lastRaw) < 0.05f) s_same++; else { s_same = 0; s_lastRaw = cur; }
                if (s_same >= 2 && cur > 5.f && cur < 120.f) g_nativeFov = cur;
            }
            g_lastApplied = 0;
        }
        g_prevDrone = droneOn;
        g_camok = true;
    } else {
        g_camok = false;
    }

    // unit auto-detect: sticky, 1 Hz, with hysteresis (see units_scale_tick)
    units_scale_tick();
    g_battleCam = fabsf(g_campos.y) >= (g_cmUnits ? 800.f : 8.f);   // splash ~1, lobby low, battle high

    // FIX (glitch): refresh the active scene name ~1x/sec for the battle gate;
    // every frame while still unknown (kills the poster-flash window).
    {   static int s_scn = 0;
        if (((++s_scn % 30) == 0 || g_sceneName == "-" || g_sceneName.empty()) && M_getScene && M_sceneName) {
            IL2Obj* sc = il2_call(M_getScene, nullptr, nullptr);
            if (sc) { IL2Obj* sn = il2_call(M_sceneName, sc, nullptr);
                      if (sn) { std::string nm = rd_name((uintptr_t)sn);
                                if (!nm.empty() && nm != g_sceneName) {
                                    g_sceneName = nm;
                                    // FIX (magnet safety): cached Transform anchors
                                    // die with the old scene -- drop every cache.
                                    g_heroes.clear(); g_stratHeroes.clear();
                                    g_rendPos.clear(); g_rendMoved.clear();
                                } } }
        }
    }

    std::vector<GHero> out;
    IL2Obj* selfTr = nullptr;
    float selfBest = 1e9f;
    int n = 0;
    IL2Obj* arr = find_all(g_heroType, &n);
    g_objcount = n;
    if (n > 128) n = 128;
    g_validCount = 0; g_infrontCount = 0; g_visCount = 0; g_moveCount = 0;
    float heroH = g_cmUnits ? 180.f : 1.8f;
    bool compOk = is_component(g_heroCls);
    bool candCreep = creep_name(cname(g_heroCls));   // FIX (ESP): never draw a creep class as heroes

    for (int i = 0; i < n; ++i) {
        IL2Obj* h = il2_at((IL2Array*)arr, i);
        if (!h) continue;
        IL2Obj* tr = (compOk && M_getTr) ? il2_call(M_getTr, h, nullptr) : nullptr;
        if (!tr) continue;
        GVec3 f = bx_vec(M_getPos ? il2_call(M_getPos, tr, nullptr) : nullptr);
        if (f.x == 0 && f.y == 0 && f.z == 0) continue;
        if (candCreep) continue;   // FIX (ESP): creep candidate class -> no boxes/lines at all
        g_validCount++;

        // track world movement: real units (heroes/minions) move, static props don't
        {
            auto it = g_lastPos.find(h);
            float mv = 0.f;
            if (it != g_lastPos.end()) {
                GVec3 p = it->second;
                float mdx = f.x - p.x, mdy = f.y - p.y, mdz = f.z - p.z;
                mv = sqrtf(mdx * mdx + mdy * mdy + mdz * mdz);
            }
            g_lastPos[h] = f;
            float tel = g_cmUnits ? 5000.f : 50.f;   // ignore teleport / respawn jumps
            if (mv > 0.0001f && mv < tel) g_moveAccum[h] += mv;
            if (g_moveAccum[h] > (g_cmUnits ? 30.f : 0.3f)) g_moveCount++;
        }

        GHero g;
        g.feet = f;
        g.head = GVec3{ f.x, f.y + heroH, f.z };
        g.hp = O_hp ? g_get<float>((uintptr_t)h + O_hp) : 100.f;
        if (O_name) g.name = rd_name(g_get<uintptr_t>((uintptr_t)h + O_name));
        float dx = f.x - g_campos.x, dy = f.y - g_campos.y, dz = f.z - g_campos.z;
        float raw = sqrtf(dx * dx + dy * dy + dz * dz);
        g.dist = raw / (g_cmUnits ? 100.f : 1.f);
        if (g.dist < selfBest) { selfBest = g.dist; selfTr = tr; }   // nearest = our own hero
        g.vis = false; g.hnx = g.hny = g.fnx = g.fny = 0;

        if (espOn && g_camok) project_hero(cam, g, sw, sh);
        // FIX (garbage boxes): candidate-loop units are NO LONGER pushed to the
        // draw list. On device the cycling candidate was a singleton SDK class
        // (SDKAgora n=1 in the screenshot) whose position coincided with jungle
        // creeps -- boxes on creeps, boxes in the lobby. The loop still runs
        // for self-anchor/movement stats; only strategy units get drawn.
        (void)g;
    }

    // bound the movement maps: object pointers churn every match and these only grow
    if (g_lastPos.size() > 4096) { g_lastPos.clear(); g_moveAccum.clear(); }

    if (g_moveCount > 0) g_lastMoveTime = CFAbsoluteTimeGetCurrent();

    // ENEMIES: units found from our own hero's transform hierarchy. Added on top of the class
    // list, so the old (working) magnet behaviour stays exactly the same.
    g_childUnits = 0;
    if (espOn && g_camok) {
        GVec3 sp{ 0, 0, 0 };
        bool haveSp = false;
        if (selfTr) {
            sp = bx_vec(il2_call(M_getPos, selfTr, nullptr));
            haveSp = !(sp.x == 0 && sp.y == 0 && sp.z == 0);
        }
        int ex = 0;
        int nR = 0, nG = 0;
        // FIX (ESP): chain EVERY strategy, stop at the first that finds units.
        // The old code ran only group_units (+ renderer when group failed).
        // extra/named/field/moving/view were defined but never called, so if
        // the class-family test failed, ESP silently drew nothing forever.
        // Cheap-to-expensive order; each is internally capped and early-outs.
        // FIX (lag): the strategy chain (FindObjectsOfType over the whole scene)
        // runs every 3rd frame; between scans cached units are reused and
        // re-merged, so tracking continues at 30Hz while scan cost drops ~3x.
        static int s_scanTick = 0;
        bool doScan = true;   // FIX (magnet): scan every frame-logic tick (30Hz);
        (void)s_scanTick;     // live per-draw reads (srcTr) keep boxes glued
        std::vector<GVec3> baseFeet;
        for (auto& hh : out) baseFeet.push_back(hh.feet);
        if (doScan) {
        // FIX (lag+delay): CHEAPEST working path first, heaviest last.
        // field = cached class lists only. renderer = the path that actually
        // worked on device (diag "R.."). group_units enumerates EVERY scene
        // object and was running first at full cost -- now last-resort and
        // throttled to 1-in-5 scans, so it can no longer stall the frame.
        // Renderer takes haveSelf=false (selfTr is only "nearest candidate to
        // camera"); self is removed centrally below, by screen-center.
        if (nG == 0) nR = renderer_units(cam, sp, false, out, sw, sh);   // device-proven path first
        if (nG == 0 && nR == 0) nR = field_units(cam, sp, haveSp, out, sw, sh);
        if (nG == 0 && nR == 0) nR = named_units(cam, selfTr, out, sw, sh);
        if (nG == 0 && nR == 0) nR = view_units(cam, sp, haveSp, out, sw, sh);
        if (nG == 0 && nR == 0) { static int s_grp = 0; if ((++s_grp % 5) == 0 && haveSp) nG = group_units(cam, sp, haveSp, out, sw, sh); }
        if (nG == 0 && nR == 0) nR = moving_units(cam, sp, haveSp, out, sw, sh);
        // FIX (vanish): a scan that comes back empty used to clear the whole draw
        // list for that frame. Reuse the last good set for up to 0.5 s -- measured
        // from the last scan that actually found something, so a dead scan can't
        // keep stale boxes alive forever.
        static double s_lastReal = 0;
        if (nG + nR > 0) s_lastReal = CFAbsoluteTimeGetCurrent();
        ex = nG + nR;
        if (ex == 0 && !g_stratHeroes.empty() && s_lastReal > 0 &&
            CFAbsoluteTimeGetCurrent() - s_lastReal < 0.5) {
            out.insert(out.end(), g_stratHeroes.begin(), g_stratHeroes.end());
            ex = (int)g_stratHeroes.size();
        }
        } else {
            out.insert(out.end(), g_stratHeroes.begin(), g_stratHeroes.end());
            ex = (int)g_stratHeroes.size();
        }

        if (doScan && ex > 0) {
            // FIX (hp/name ESP): renderer/group heroes have no hp or name (they
            // were hardcoded 100/blank -- health bar never moved, Name ESP blank).
            // Run the field path into a scratch list and copy hp/max/name onto
            // any drawn hero standing at the same feet position.
            std::vector<GHero> tmpF;
            field_units(cam, sp, haveSp, tmpF, sw, sh, true);
            float tolE = g_cmUnits ? 250.f : 2.5f;   // logic feet vs mesh origin can differ
            for (auto& h : out) {
                if (h.srcObj) continue;
                for (auto& f : tmpF) {
                    float dx = h.feet.x - f.feet.x, dz = h.feet.z - f.feet.z;
                    if (sqrtf(dx*dx + dz*dz) < tolE) {
                        h.hp = f.hp; h.hpMax = f.hpMax; h.name = f.name;
                        h.srcObj = f.srcObj; h.hpOff = f.hpOff; h.nameOff = f.nameOff;
                        break;
                    }
                }
            }
        }

        // duplicate boxes are folded at DRAW time by object identity (see hero_key).
        // The old position-radius merge here (120 cm) culled a real enemy whenever
        // any second unit stood within 1.2 m of it -- the "box disappears in a
        // teamfight" report.
        if (ex > 0) {
            if (nG > 0) {
                char b[80];
                snprintf(b, sizeof(b), "G%d L%d %s", nG, g_grpLvl, g_grpName.c_str());
                g_unitDiag = b;
            } else {
                char b[220];
                snprintf(b, sizeof(b), "R%d (G0) %s", nR, g_unitDiag.c_str());
                g_unitDiag = b;
            }
        }
        if (ex > 0) g_stratT = CFAbsoluteTimeGetCurrent();
        else if (CFAbsoluteTimeGetCurrent() - g_stratT > 3.0) g_strat = 0;
        if (true) {
            g_childUnits = ex;
            // drop the box on ourselves (the unit list contains us too).
            // FIX (ESP): was gated on ex>0, so candidate-class units were never
            // self-filtered and a wrong selfTr could eat the only real hero.
            float tol = g_cmUnits ? 100.f : 1.f;
            std::vector<GHero> keep;
            keep.reserve(out.size());
            for (auto& hh : out) {
                if (haveSp) {
                    float dx = hh.feet.x - sp.x, dy = hh.feet.y - sp.y, dz = hh.feet.z - sp.z;
                    if (sqrtf(dx * dx + dy * dy + dz * dz) < tol) continue;   // that's us
                }
                keep.push_back(hh);
            }
            {   // FIX (self-box): the camera is glued to OUR hero in this game,
                // so the unit nearest screen-center IS us -- but ONLY when we have
                // no world anchor. With a valid selfTr the distance test above is
                // exact, and the centre test was eating the enemy you were fighting
                // (he stands at screen-centre too), which is the box that vanished
                // on contact.
                if (!haveSp) {
                    int selfIdx = -1; float selfCD = 1e9f;
                    for (size_t i = 0; i < keep.size(); ++i) {
                        if (!keep[i].vis) continue;
                        float cx = keep[i].fnx - 0.5f, cy = keep[i].fny - 0.5f;
                        float cd = cx * cx + cy * cy;
                        if (cd < selfCD) { selfCD = cd; selfIdx = (int)i; }
                    }
                    if (selfIdx >= 0 && selfCD < 0.0144f) keep.erase(keep.begin() + selfIdx);
                }
            }
            out.swap(keep);

            // jungle camps / monsters: no box, no line. Class name or GameObject
            // name says what it is; both are cheap to read once per tracked unit.
            {
                std::vector<GHero> kep;
                kep.reserve(out.size());
                for (auto& hh : out) {
                    IL2Obj* src = hh.srcObj ? hh.srcObj : hh.srcTr;
                    if (monster_obj(src)) continue;
                    kep.push_back(hh);
                }
                out.swap(kep);
            }
            if (doScan) {   // FIX (lag): cache strategy-only units for off-scan frames
                g_stratHeroes.clear();
                for (auto& hh : out) {
                    bool fromBase = false;
                    for (auto& bf : baseFeet)
                        if (bf.x == hh.feet.x && bf.y == hh.feet.y && bf.z == hh.feet.z) { fromBase = true; break; }
                    if (!fromBase) g_stratHeroes.push_back(hh);
                }
            }
        }
    }

    if (g_visCount > 0) g_lastVisTime = CFAbsoluteTimeGetCurrent();

    // deadlock guard: nothing on screen for a while -> forget lock + confidence, cycle again
    if (!g_manual && CFAbsoluteTimeGetCurrent() - g_lastVisTime > 3.0) {
        if (g_locked || g_confident) { g_locked = false; g_confident = false; }
    }

    // lock only when it looks like real units: visible AND (moving, has an hp field, or we know the class by name)
    if (!g_locked && g_visCount >= 1 && (g_confident || g_manual || g_moveCount >= 1 || O_hp != 0)) g_locked = true;

    // keep cycling candidates until locked (but never walk away from a confident hero-named class)
    bool pinned = g_namedPickRank >= 70 && g_namedPick >= 0 && g_visCount > 0 &&
                  g_namedPick < (int)g_namedCls.size() && g_candIdx < (int)g_cands.size() &&
                  g_cands[g_candIdx] == g_namedCls[g_namedPick];
    if (espOn && !g_locked && !pinned && !g_manual && g_cands_ready && !g_cands.empty()) {
        double now = CFAbsoluteTimeGetCurrent();
        if (now - g_candSince > 1.5) {
            int nxt = g_candIdx + 1;
            if (nxt >= (int)g_cands.size()) { nxt = 0; g_rounds++; }
            set_candidate(nxt);
        }
    }

    if (aimOn && g_camok && ctr && !out.empty()) {
        GHero* best = nullptr;
        float bd = 1e9f;
        float lim = aimFov / (float)(sw > 0 ? sw : 1);
        for (auto& g : out) {
            if (!g.vis) continue;
            float cx = g.hnx - 0.5f, cy = g.hny - 0.5f;
            float dd = sqrtf(cx * cx + cy * cy);
            if (dd < lim && dd < bd) { bd = dd; best = &g; }
        }
        // FIX (joystick+fire spin): camera rotation REMOVED entirely. Every
        // variant (snap, slerp, clamped) still swung the whole screen while
        // moving + firing. Aim Assist no longer touches the camera; ESP
        // box/line tracking is unaffected. (best target still computed above
        // for future use; deliberately unused.)
        (void)best; (void)bd; (void)lim;
    }

    g_heroes = std::move(out);
}

static void gm_tick_main(void) {
    if (![NSThread isMainThread]) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
    // FIX (lag): full frame logic at 30Hz instead of 60 (reprojection in
    // drawRect keeps boxes glued between scans, so 30Hz logic feels smooth).
    static int s_fr = 0;
    if ((++s_fr & 1) == 0) return;
    if (!g_t0) g_t0 = CFAbsoluteTimeGetCurrent();

    // 1) initialize the engine (il2cpp + UnityEngine + Camera). Drone works after this.
    if (!g_inited) {
        double now = CFAbsoluteTimeGetCurrent();
        if (now - g_lastBoot < 3.0) return;
        g_lastBoot = now;
        il2_init();
        return;
    }

    // 2) engine is live: camera + drone + esp run every tick, regardless of ESP discovery
    gm_frame();

    // 2b) no enemy units found for a while -> refresh the class list (throttled, so no lag)
    {
        static double lastUnitScan = 0;
        double tn = CFAbsoluteTimeGetCurrent();
        if (pref("TIFFANY_esp_enable", false) && g_cands_ready && g_childUnits == 0) {
            if (lastUnitScan <= 0) lastUnitScan = tn;
            else if (tn - lastUnitScan > 12.0) {
                lastUnitScan = tn;
                g_cands_ready = false;
                g_scans = 0;
                g_state = 1;
                g_stage = "rescan units";
            }
        } else {
            lastUnitScan = tn;
        }
    }

    // 3) build / rebuild hero candidate list when needed
    double now = CFAbsoluteTimeGetCurrent();
    if (!g_locked && g_cands_ready && g_rounds >= 1 && g_rescans < 6) {
        g_rounds = 0;
        g_rescans++;
        g_scans = 0;
        g_state = 1;
        g_stage = "rescan";
        g_cands_ready = false;
    }
    if (!g_cands_ready) {
        double iv = g_scans >= 15 ? 8.0 : 4.0;
        if (now - g_lastDiscover > iv) {
            g_lastDiscover = now;
            discover();
        }
    }
}

// ---------------- overlay ----------------
// small tap area in the bottom-right corner: tap = next candidate class (manual select)
static CGRect g_tapRect(CGRect b) {
    // FIX (glitch): was a 216x110 block floating mid-screen even on splash.
    // Smaller, and now only drawn in battle (see drawRect gate).
    return CGRectMake(b.size.width * 0.5f - 88, 6, 176, 76);
}
static double g_touchT0 = 0;

@interface GView : UIView @end
@implementation GView
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    return CGRectContainsPoint(g_tapRect(self.bounds), point) ? self : nil;
}
- (void)touchesBegan:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    g_touchT0 = CFAbsoluteTimeGetCurrent();
}
- (void)touchesEnded:(NSSet<UITouch*>*)touches withEvent:(UIEvent*)event {
    UITouch* t = [touches anyObject];
    if (!t) return;
    CGPoint p = [t locationInView:self];
    if (!CGRectContainsPoint(g_tapRect(self.bounds), p)) return;
    if (CFAbsoluteTimeGetCurrent() - g_touchT0 < 0.45) return;   // hold ~half second
    if (g_cands.empty()) return;
    g_manual = true;
    int nxt = g_candIdx + 1;
    if (nxt >= (int)g_cands.size()) nxt = 0;
    set_candidate(nxt);
    g_locked = false;
    g_confident = false;
}
- (void)drawRect:(CGRect)rect {
    CGContextRef c = UIGraphicsGetCurrentContext();
    if (!c) return;
    bool inMatch = battle_now();   // FIX (glitch): debug panels only in battle

    UIFont* f = [UIFont fontWithName:@"Menlo" size:10];
    if (!f) f = [UIFont boldSystemFontOfSize:10];
    NSDictionary* at = @{ NSFontAttributeName: f,
                          NSForegroundColorAttributeName: [UIColor colorWithRed:0.45f green:1.f blue:0.45f alpha:1.f] };

    char info[768];
    if (g_inited) {
        snprintf(info, sizeof(info),
                 "V6 %s\ncls:%s [%d/%zu] L:%d\nn:%d val:%d inf:%d vis:%d\ncam:%d units:%s fov:%.0f nf:%.0f\nobjs:%d enum:%d cands:%zu r:%d\nesp:%d drone:%d zoom:%.1f\nhp:%zu name:%zu scn:%s",
                 g_stage.c_str(),
                 cname(g_heroCls).c_str(), g_candIdx + 1, g_cands.size(), g_locked ? 1 : 0,
                 g_objcount, g_validCount, g_infrontCount, g_visCount,
                 g_camok ? 1 : 0, g_cmUnits ? "cm" : "m", g_camfov, g_nativeFov,
                 g_totalObjs, g_enumMode, g_cands.size(), g_rescans,
                 pref("TIFFANY_esp_enable", false) ? 1 : 0,
                 pref("TIFFANY_drone_enable", false) ? 1 : 0,
                 preff("TIFFANY_drone_zoom", 1.6f),
                 O_hp, O_name, g_sceneName.c_str());
    } else {
        snprintf(info, sizeof(info), "V6 %s\nimg:%d objs:%d enum:%d s:%d",
                 g_stage.c_str(), g_imgCount, g_totalObjs, g_enumMode, g_scans);
    }
    NSString* ls = [NSString stringWithUTF8String:info];
    CGSize lsz = [ls sizeWithAttributes:at];
    if (inMatch) {
        CGContextSetRGBFillColor(c, 0, 0, 0, 0.65);
        CGContextFillRect(c, CGRectMake(4, 4, lsz.width + 10, lsz.height + 10));
        [ls drawAtPoint:CGPointMake(9, 9) withAttributes:at];
    }

    // candidate list (right side) -- battle only, capped height (was 42 lines
    // covering the whole right edge of the screen in lobby and match alike)
    if (inMatch && !g_cands.empty()) {
        NSMutableString* cs = [NSMutableString stringWithFormat:@"CANDS %zu\n", g_cands.size()];
        int maxc = (int)g_cands.size(); if (maxc > 14) maxc = 14;
        for (int i = 0; i < maxc; ++i) {
            if (i == g_candIdx) [cs appendFormat:@">%d n%d %s\n", i + 1, g_candCount[i], cname(g_cands[i]).c_str()];
            else [cs appendFormat:@" %d n%d %s\n", i + 1, g_candCount[i], cname(g_cands[i]).c_str()];
        }
        UIFont* cf = [UIFont fontWithName:@"Menlo" size:9];
        if (!cf) cf = [UIFont systemFontOfSize:9];
        NSDictionary* at2 = @{ NSFontAttributeName: cf,
                               NSForegroundColorAttributeName: [UIColor colorWithRed:0.75f green:1.f blue:0.75f alpha:1.f] };
        CGSize csz = [cs sizeWithAttributes:at2];
        CGFloat cx0 = rect.size.width - csz.width - 14;
        CGContextSetRGBFillColor(c, 0, 0, 0, 0.72);
        CGContextFillRect(c, CGRectMake(cx0 - 6, 6, csz.width + 12, csz.height + 12));
        [cs drawAtPoint:CGPointMake(cx0, 12) withAttributes:at2];
    }

    // named-class hits (bottom-left): tells us exactly which class names exist in this build
    if (inMatch && !g_namedName.empty()) {
        NSMutableString* ns = [NSMutableString stringWithFormat:@"NAMED %zu", g_namedName.size()];
        int shown = 0;
        for (size_t i = 0; i < g_namedName.size() && shown < 6; ++i) {
            if (g_namedCount[i] <= 0) continue;
            [ns appendFormat:@"\n%s%s n=%d", ((int)i == g_namedPick) ? ">" : " ",
             g_namedName[i].c_str(), g_namedCount[i]];
            shown++;
        }
        UIFont* nf = [UIFont fontWithName:@"Menlo" size:9];
        if (!nf) nf = [UIFont systemFontOfSize:9];
        NSDictionary* at3 = @{ NSFontAttributeName: nf,
                               NSForegroundColorAttributeName: [UIColor colorWithRed:1.f green:0.85f blue:0.4f alpha:1.f] };
        CGSize nsz = [ns sizeWithAttributes:at3];
        CGFloat nx0 = 8;
        CGFloat ny0 = rect.size.height - nsz.height - 14;
        CGContextSetRGBFillColor(c, 0, 0, 0, 0.72);
        CGContextFillRect(c, CGRectMake(nx0 - 4, ny0 - 4, nsz.width + 10, nsz.height + 10));
        [ns drawAtPoint:CGPointMake(nx0, ny0) withAttributes:at3];
    }

    // tap button: current class + "HOLD = NEXT" -- battle only (was drawn on
    // splash/lobby as an empty - [0/0] block floating mid-screen)
    if (inMatch && !g_cands.empty()) {
        CGRect br = g_tapRect(rect);
        CGContextSetRGBFillColor(c, 0, 0, 0, 0.7);
        CGContextFillRect(c, br);
        CGContextSetRGBStrokeColor(c, 0.4f, 1.f, 0.4f, 0.95f);
        CGContextSetLineWidth(c, 1.2);
        CGContextStrokeRect(c, br);

        UIFont* bf = [UIFont fontWithName:@"Menlo" size:9];
        if (!bf) bf = [UIFont systemFontOfSize:9];
        NSDictionary* atb = @{ NSFontAttributeName: bf,
                               NSForegroundColorAttributeName: [UIColor colorWithRed:0.6f green:1.f blue:0.6f alpha:1.f] };

        static std::string cnStr;   // FIX: was dangling .c_str() on a temporary
        cnStr = (g_cands.empty() || g_candIdx >= (int)g_cands.size()) ? std::string("-") : cname(g_cands[g_candIdx]);
        const char* cn = cnStr.c_str();
        int cn2 = (g_candIdx < (int)g_cands.size()) ? g_candCount[g_candIdx] : 0;
        NSString* l1 = [NSString stringWithFormat:@"%s [%d/%zu]", cn, g_cands.empty() ? 0 : g_candIdx + 1, g_cands.size()];
        NSString* l2 = [NSString stringWithFormat:@"n=%d  HOLD=NEXT", cn2];
        NSString* l3 = [NSString stringWithFormat:@"vis=%d kid=%d lock=%d cam=%d esp=%d",
                        g_visCount, g_childUnits, g_locked ? 1 : 0, g_camok ? 1 : 0,
                        pref("TIFFANY_esp_enable", false) ? 1 : 0];
        NSString* l4 = [NSString stringWithFormat:@"%s", g_unitDiag.empty() ? "-" : g_unitDiag.c_str()];
        [l1 drawAtPoint:CGPointMake(br.origin.x + 6, br.origin.y + 7) withAttributes:atb];
        [l2 drawAtPoint:CGPointMake(br.origin.x + 6, br.origin.y + 27) withAttributes:atb];
        [l3 drawAtPoint:CGPointMake(br.origin.x + 6, br.origin.y + 47) withAttributes:atb];
        [l4 drawAtPoint:CGPointMake(br.origin.x + 6, br.origin.y + 67) withAttributes:atb];
    }

    double now = CFAbsoluteTimeGetCurrent();
    bool showPages = inMatch && !g_diag.empty() && (now - g_t0 < 60.0);
    if (showPages) {
        int per = 8;
        int total = (int)g_diag.size();
        int pages = (total + per - 1) / per;
        if (pages < 1) pages = 1;
        double t = now - g_t0;
        int page = pages ? (int)((long long)(t / 3.0) % pages) : 0;
        NSMutableString* s = [NSMutableString stringWithFormat:@"[%d/%d] %s\n", page + 1, pages, g_stage.c_str()];
        for (int i = page * per; i < (page + 1) * per && i < total; ++i)
            [s appendFormat:@"%s\n", g_diag[i].c_str()];
        CGSize sz = [s sizeWithAttributes:at];
        CGContextSetRGBFillColor(c, 0, 0, 0, 0.6);
        CGContextFillRect(c, CGRectMake(4, 4 + lsz.height + 12, sz.width + 8, sz.height + 8));
        [s drawAtPoint:CGPointMake(8, 4 + lsz.height + 16) withAttributes:at];
    }

    if (!pref("TIFFANY_esp_enable", false)) return;
    // FIX (glitch): boxes/lines ONLY in battle. Lobby/menu cameras project
    // showroom models as "visible units" -- that was the random lobby boxes.
    if (!inMatch) return;
    // ESP ON => always draw whatever is visible for the selected class (no lock gating)
    bool box = pref("TIFFANY_esp_box", true);
    bool nm  = pref("TIFFANY_esp_name", true);
    bool hp  = pref("TIFFANY_esp_health", true);
    bool ds  = pref("TIFFANY_esp_distance", true);
    bool ln  = pref("TIFFANY_esp_lines", true);
    CGFloat W = rect.size.width, H = rect.size.height;
    std::vector<uintptr_t> drawn;
    for (auto& g : g_heroes) {
        // FIX (magnet): re-project world feet/head EVERY draw with the live
        // camera. Scan-time screen coords froze while the camera moved, so
        // boxes trailed behind models ("laggy, not stuck"). World positions
        // come from the scan; screen positions are always fresh now.
        if (g.srcTr && M_getPos) {   // FIX (magnet): live position per draw --
            GVec3 live = bx_vec(il2_call(M_getPos, g.srcTr, nullptr));   // box glued to the moving model
            if (!(live.x == 0 && live.y == 0 && live.z == 0)) {
                g.feet = live;
                float hh2 = g_cmUnits ? 180.f : 1.8f;
                g.head = GVec3{ live.x, live.y + hh2, live.z };
                float dxl = live.x - g_campos.x, dyl = live.y - g_campos.y, dzl = live.z - g_campos.z;
                g.dist = sqrtf(dxl*dxl + dyl*dyl + dzl*dzl) / (g_cmUnits ? 100.f : 1.f);
            }
        }
        if (g.srcObj) {   // FIX (hp/name ESP): live values every draw
            if (g.hpOff) { float v = rd_hp_at(g.srcObj, g.hpOff); if (v > 0.f) g.hp = v; }
            if (g.nameOff) { std::string nm2 = rd_name(g_get<uintptr_t>((uintptr_t)g.srcObj + g.nameOff));
                             if (!nm2.empty()) g.name = nm2; }
        }
        if (g_camObj) {
            float fnx2, fny2, hnx2, hny2;
            bool okf2 = project_pt(g_camObj, g.feet, fnx2, fny2, (int)(W * g_scale), (int)(H * g_scale));
            bool okh2 = okf2 && project_pt(g_camObj, g.head, hnx2, hny2, (int)(W * g_scale), (int)(H * g_scale));
            if (okf2) {
                // head behind the near plane (you are standing on top of him):
                // derive it instead of dropping the box
                if (!okh2) { hnx2 = fnx2; hny2 = fny2 - head_norm_height(g.dist); }
                g.fnx = fnx2; g.fny = fny2; g.hnx = hnx2; g.hny = hny2;
                g.hok = okh2;   // real head projected -> box top can use it
                g.vis = (fnx2 > -0.15f && fnx2 < 1.15f && fny2 > -0.15f && fny2 < 1.15f);
            } else { g.vis = false; g.hok = false; }
        }
        // one box per game object, and a short hold through a bad read
        const uintptr_t key = hero_key(g);
        if (key) {
            bool seen = false;
            for (auto d : drawn) if (d == key) { seen = true; break; }
            if (seen) continue;
            drawn.push_back(key);
        }
        if (g.vis) {
            if (key) smooth_screen(key, g.fnx, g.fny, g.hnx, g.hny);
        } else if (!screen_hold(key, g.fnx, g.fny, g.hnx, g.hny)) {
            continue;
        }
        CGFloat x1 = g.hnx * W, y1 = g.hny * H;
        CGFloat x2 = g.fnx * W, y2 = g.fny * H;
        CGFloat bot = y2;   // feet point anchors the box (renderer origins sit mid-model)
        double th2 = tan((double)g_camfov * 3.14159265 / 360.0);
        float depthM = g.dist > 0.5f ? g.dist : 30.f;
        // FIX (aspect): screen-true box height from depth+FOV instead of projecting a
        // world-space head point -- in top-down view that overshot into tall skinny
        // rectangles floating off the model. 2.2m ~ hero model incl. effects.
        CGFloat h = (CGFloat)(2.2 / (2.0 * depthM * th2)) * H;
        if (h < 14) h = 14;
        if (h > H * 0.5f) h = H * 0.5f;
        // FIX (glue): when the head point actually projected, it IS the top of the
        // model -- use it. The FOV estimate above is only a fallback for frames
        // where the head sits behind the near plane. This is what makes the box
        // hug the hero instead of sitting a few pixels low/high while moving.
        if (g.hok && y1 < bot - 8.f) {
            h = bot - y1;
            if (h > H * 0.9f) h = H * 0.9f;
            if (h < 14.f) h = 14.f;   // head and feet nearly overlap -> keep it visible
        }
        CGFloat top = bot - h;
        CGFloat cx = (x1 + x2) * 0.5f;
        CGFloat w = MAX(h * 0.45f, 16.f);
        CGFloat lx = cx - w * 0.5f;
        if (box) {
            CGContextSetLineWidth(c, 1.5);
            CGContextSetRGBStrokeColor(c, 1, 1, 1, .9);
            CGContextStrokeRect(c, CGRectMake(lx, top, w, h));
        }
        if (hp) {
            float frac = g.hpMax > 0.f ? g.hp / g.hpMax : g.hp / 100.f;
            CGFloat hh = h * MIN(1.f, MAX(0.f, frac));
            CGContextSetRGBFillColor(c, 0, 0, 0, .55);
            CGContextFillRect(c, CGRectMake(lx - 8, top, 3, h));
            CGContextSetRGBFillColor(c, 0, 1, 0, .95);
            CGContextFillRect(c, CGRectMake(lx - 8, top + (h - hh), 3, hh));
        }
        if (ln) {
            CGContextSetRGBStrokeColor(c, 1, 1, 1, .25);
            CGContextSetLineWidth(c, 1);
            CGContextMoveToPoint(c, W * .5f, 0);
            CGContextAddLineToPoint(c, cx, top);
            CGContextStrokePath(c);
        }
        if (nm && !g.name.empty()) {
            NSString* s = [NSString stringWithUTF8String:g.name.c_str()];
            if (s) [s drawAtPoint:CGPointMake(lx, top - 15)
                    withAttributes:@{ NSFontAttributeName: [UIFont boldSystemFontOfSize:11],
                                      NSForegroundColorAttributeName: [UIColor whiteColor] }];
        }
        if (ds) {
            NSString* s = [NSString stringWithFormat:@"%dM", (int)g.dist];
            [s drawAtPoint:CGPointMake(lx, top - 28)
             withAttributes:@{ NSFontAttributeName: [UIFont systemFontOfSize:10],
                               NSForegroundColorAttributeName: [UIColor yellowColor] }];
        }
    }
}
@end

// ---------------- overlay window ----------------
// The paid tool draws on its OWN UIWindow above the game, not as a subview of
// the game's key window. That difference matters more than it looks: a subview
// inherits the game's layer tree, so every time the game rebuilds views (back
// from shop, death cam, rotate, popup) it can be clipped, sent behind, or
// re-laid-out -- which is one of the ways boxes "vanish" mid-fight. A window at
// alert+1 cannot be covered by the game at all.
@interface PassWin : UIWindow @end
@implementation PassWin
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    // The overlay's root view is a full-screen transparent GView. Never let the
    // window hierarchy decide -- a plain container view "claims" every point and
    // then the game gets no touches at all (that is exactly what happened when
    // this was a subview of the key window). Decide here instead: the hold
    // button rect goes to us, everything else returns nil so UIKit hands the
    // touch to the next window down, i.e. the game.
    UIView* v = self.rootViewController.view;
    if (!v || v.hidden || v.alpha < 0.01f || !v.window) return nil;
    CGPoint p = [v convertPoint:point fromView:self];
    if (CGRectContainsPoint(g_tapRect(v.bounds), p)) return v;
    return nil;
}
@end

@interface GLayer : NSObject
@property (nonatomic, strong) UIWindow* win;
@property (nonatomic, strong) GView* view;
@property (nonatomic, strong) CADisplayLink* link;
@end

@implementation GLayer
+ (instancetype)shared {
    static GLayer* s;
    static dispatch_once_t o;
    dispatch_once(&o, ^{ s = [[GLayer alloc] init]; });
    return s;
}
- (UIWindowScene*)findScene {
    if (@available(iOS 13.0, *)) {
        for (UIScene* sc in [UIApplication sharedApplication].connectedScenes) {
            if ([sc isKindOfClass:[UIWindowScene class]] &&
                sc.activationState == UISceneActivationStateForegroundActive &&
                ((UIWindowScene*)sc).windows.count > 0) return (UIWindowScene*)sc;
        }
    }
    return nil;
}
- (void)teardown {
    [self.link invalidate];
    self.link = nil;
    [self.view removeFromSuperview];
    self.view = nil;
    self.win.hidden = YES;
    self.win = nil;
}
- (GView*)makeViewForWindow:(UIWindow*)w {
    // full-screen transparent draw surface; it IS the window's root view
    GView* v = [[GView alloc] initWithFrame:w.bounds];
    v.backgroundColor = [UIColor clearColor];
    v.opaque = NO;
    v.userInteractionEnabled = YES;   // touches are filtered in PassWin.hitTest
    v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    return v;
}
- (void)attachToWindow:(UIWindow*)w view:(GView*)v {
    self.win = w;
    self.view = v;
    self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}
- (void)start {
    if (!g_t0) g_t0 = CFAbsoluteTimeGetCurrent();
    UIWindowScene* ws = nil;
    if (@available(iOS 13.0, *)) {
        ws = [self findScene];
        if (!ws) {   // scene not up yet (splash / very first frames)
            if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self start]; });
            return;
        }
        if (self.win && self.win.windowScene != ws) [self teardown];
    }
    if (self.win && self.win.hidden) [self teardown];
    if (!self.win) {
        PassWin* w = nil;
        if (@available(iOS 13.0, *)) {
            w = [[PassWin alloc] initWithWindowScene:ws];
        } else {
            w = [[PassWin alloc] initWithFrame:[UIScreen mainScreen].bounds];
        }
        w.windowLevel = UIWindowLevelAlert + 1.0;   // above the game, above its popups
        w.backgroundColor = [UIColor clearColor];
        w.opaque = NO;
        // FIX (dead touches): root view = the draw view itself. With a plain
        // UIViewController.view wrapper in between, that invisible view claims
        // every touch and the game stops receiving input entirely.
        GView* v = [self makeViewForWindow:w];
        UIViewController* vc = [[UIViewController alloc] init];
        vc.view = v;
        w.rootViewController = vc;
        w.hidden = NO;   // NOT makeKeyAndVisible: the game must stay the key window
        [self attachToWindow:w view:v];
    }
    [self.view.superview bringSubviewToFront:self.view];
}
- (void)tick:(CADisplayLink*)l {
    CGRect b = self.view.bounds;
    CGFloat sc = [UIScreen mainScreen].nativeScale;
    if (b.size.width > 0 && b.size.height > 0) {
        g_scale = sc > 0 ? sc : 2;
        g_scrW = (int)(b.size.width * g_scale);
        g_scrH = (int)(b.size.height * g_scale);
    }
    gm_tick_main();
    [self.view setNeedsDisplay];
}
@end

__attribute__((constructor))
static void GLayerBoot(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [[GLayer shared] start];
        [NSTimer scheduledTimerWithTimeInterval:1.0 repeats:YES block:^(NSTimer* t) {
            [[GLayer shared] start];
        }];
    });
}

// ===== TIFFANY END v6 OK : agar ye line dikhe to poora file save hua hai =====
