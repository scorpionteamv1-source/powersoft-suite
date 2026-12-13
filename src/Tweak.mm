#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <zlib.h>

// TIFFANY — LOCAL UI v0.4 (single file)
// Floating "T" button -> panel like the screenshot. Everything local:
// Apply only saves a choice in NSUserDefaults. No internet.

static UIColor *C(uint32_t h){return [UIColor colorWithRed:((h>>16)&255)/255.0 green:((h>>8)&255)/255.0 blue:(h&255)/255.0 alpha:1];}
static UIImage *S(NSString *n,CGFloat s){return [UIImage systemImageNamed:n withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:s weight:UIImageSymbolWeightSemibold]];}
// Skin pack hosted on GitHub (upload Skins/Alucard_Star_Wars.zip to the repo)
static NSString * const kTiffanyPackURL = @"https://raw.githubusercontent.com/sezkc16/TiffanyDyli/main/Skins/Alucard%20Star%20Wars%20by%20Toji_iOS.zip";
@interface Tiff : NSObject
@property (nonatomic,strong) UIWindow *win;
@property (nonatomic,strong) UIButton *floatBtn,*restoreBtn,*closeBtn;
@property (nonatomic,strong) UIView *panel,*side,*content,*gridBox;
@property (nonatomic,strong) UIScrollView *grid,*sideScroll;
@property (nonatomic,strong) UILabel *sub,*status;
@property (nonatomic,strong) UITextField *search;
@property (nonatomic,strong) NSArray *menu;
@property (nonatomic,strong) NSMutableArray *sideBtns;
@property (nonatomic,assign) NSInteger sec;
@property (nonatomic,strong) NSString *q;
@property (nonatomic,assign) BOOL show,installed;
@property (nonatomic,strong) UITextField *licenseField;
@property (nonatomic,strong) UILabel *licenseStatus;
// method declarations (silences -Wobjc-method-access, needed when a
// method is messagesent before its definition further down the file)
- (void)rotated; - (UIWindow*)findWin; - (void)install; - (void)tryInstall:(NSInteger)n;
- (void)makeFloat; - (void)dragFloat:(UIPanGestureRecognizer*)g; - (void)tapFloat;
- (CGFloat)sideW; - (void)layout; - (void)makePanel; - (void)makeSide;
- (void)sideStyles; - (void)sideTap:(UIButton*)b; - (void)close; - (void)showPanelBy:(BOOL)show;
- (void)toast:(NSString*)text; - (NSString*)title; - (NSString*)heroName;
- (NSString*)key:(NSString*)skin; - (void)build;
- (void)searchChanged:(UITextField*)f; - (void)fillGrid;
- (void)applyTap:(UIButton*)b; - (void)restoreAll;
- (BOOL)isImportSection; - (NSString*)importFolder; - (NSArray*)importedFiles;
- (void)fillImported;
- (UIView*)importCard:(NSString*)file w:(CGFloat)w h:(CGFloat)h idx:(NSInteger)idx;
- (void)buildSettingsInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch;
- (UIView*)settingsSwitchRowY:(CGFloat)y width:(CGFloat)cw title:(NSString*)title subtitle:(NSString*)subtitle on:(BOOL)on action:(SEL)sel;
- (void)streamerToggled:(UISwitch*)sw; - (void)hapticsToggled:(UISwitch*)sw;
- (void)opacityChanged:(UISlider*)sl; - (void)activateLicenseTapped:(UIButton*)btn;
- (void)threeFingerTapped:(UITapGestureRecognizer*)g;
- (void)buildESPInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch;
- (void)buildAimInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch;
- (void)espToggled:(UISwitch*)sw; - (void)aimToggled:(UISwitch*)sw;
- (void)aimFovChanged:(UISlider*)sl; - (void)aimSmoothChanged:(UISlider*)sl;
- (void)aimPartChanged:(UISegmentedControl*)sc;
- (void)buildDroneInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch;
- (void)droneToggled:(UISwitch*)sw; - (void)droneZoomChanged:(UISlider*)sl; - (void)droneFovChanged:(UISlider*)sl;
- (UIView*)makePackCardWithWidth:(CGFloat)w height:(CGFloat)h;
- (void)packApplyTapped:(UIButton*)btn;
- (void)packRestoreTapped:(UIButton*)btn;
- (void)downloadAndApplyPack; - (void)applyExtractedPack:(NSString*)extractDir;
- (BOOL)extractPackAtPath:(NSString*)zipPath toFolder:(NSString*)destDir error:(NSString**)outErr;
- (NSString*)packRelativePath:(NSString*)name;
- (NSString*)findGameAssetsRoot;
- (NSInteger)replacePackFilesFromDir:(NSString*)packDir gameRoot:(NSString*)root;
- (void)restorePackFiles;
@end

@implementation Tiff
+ (instancetype)shared{static Tiff *t;static dispatch_once_t o;dispatch_once(&o,^{t=[[self alloc]init];});return t;}
- (instancetype)init{
  self=[super init];
  if(self){
    _sec=0;_q=@"";
    _menu=@[@"Skins",@"Recall Effects",@"Drone View",@"Elimination",@"ESP",@"Aim Assist",@"Settings"];
    _sideBtns=[NSMutableArray array];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(rotated) name:UIDeviceOrientationDidChangeNotification object:nil];
  }
  return self;
}
- (void)rotated{if(self.panel&&!self.panel.hidden){[self layout];[self build];}}
- (UIWindow*)findWin{
  if(@available(iOS 13.0,*)){
    for(UIScene *sc in [UIApplication sharedApplication].connectedScenes){
      if([sc isKindOfClass:[UIWindowScene class]]&&sc.activationState==UISceneActivationStateForegroundActive){
        UIWindowScene *ws=(UIWindowScene*)sc;
        for(UIWindow *w in ws.windows)if(w.isKeyWindow)return w;
        return ws.windows.firstObject;
      }
    }
  }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  return [UIApplication sharedApplication].windows.firstObject;
#pragma clang diagnostic pop
}
- (void)install{if(self.installed)return;self.installed=YES;[self tryInstall:0];}
- (void)tryInstall:(NSInteger)n{
  UIWindow *w=[self findWin];
  if(!w){if(n<30){dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{ [self tryInstall:n+1]; });}return;}
  self.win=w;[self makeFloat];[self makePanel];
  NSLog(@"[TIFFANY] UI installed");
}
- (void)makeFloat{
  UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];
  b.frame=CGRectMake(14,100,50,50);b.layer.cornerRadius=25;
  b.backgroundColor=[C(0x10231A)colorWithAlphaComponent:0.92];
  b.layer.borderWidth=1.5;b.layer.borderColor=C(0x2EE66B).CGColor;
  b.layer.shadowColor=UIColor.blackColor.CGColor;b.layer.shadowOpacity=0.35;b.layer.shadowRadius=8;
  [b setTitle:@"T" forState:UIControlStateNormal];
  [b setTitleColor:C(0x2EE66B) forState:UIControlStateNormal];
  b.titleLabel.font=[UIFont systemFontOfSize:23 weight:UIFontWeightBlack];
  [b addTarget:self action:@selector(tapFloat) forControlEvents:UIControlEventTouchUpInside];
  [b addGestureRecognizer:[[UIPanGestureRecognizer alloc]initWithTarget:self action:@selector(dragFloat:)]];
  self.floatBtn=b;
  b.hidden=[[NSUserDefaults standardUserDefaults]boolForKey:@"TIFFANY_streamer"];
  [self.win addSubview:b];
  UITapGestureRecognizer *tg=[[UITapGestureRecognizer alloc]initWithTarget:self action:@selector(threeFingerTapped:)];
  tg.numberOfTouchesRequired=3;tg.numberOfTapsRequired=2;tg.cancelsTouchesInView=NO;
  [self.win addGestureRecognizer:tg];
}
- (void)threeFingerTapped:(UITapGestureRecognizer*)g{
  if(g.state!=UIGestureRecognizerStateRecognized) return;
  BOOL streamer=[[NSUserDefaults standardUserDefaults]boolForKey:@"TIFFANY_streamer"];
  if(streamer){
    self.floatBtn.hidden=!self.floatBtn.hidden;
    [self.win bringSubviewToFront:self.floatBtn];
    NSLog(@"[TIFFANY] Streamer mode: icon %@", self.floatBtn.hidden?@"hidden":@"shown");
  }else{
    [self showPanelBy:!self.show];
  }
}
- (void)dragFloat:(UIPanGestureRecognizer*)g{
  UIView *w=self.floatBtn.superview;CGPoint t=[g translationInView:w];
  CGRect f=self.floatBtn.frame;f.origin.x+=t.x;f.origin.y+=t.y;
  f.origin.x=MAX(4,MIN(f.origin.x,w.bounds.size.width-f.size.width-4));
  f.origin.y=MAX(4,MIN(f.origin.y,w.bounds.size.height-f.size.height-4));
  self.floatBtn.frame=f;CGPoint z=t;z.x=0;z.y=0;[g setTranslation:z inView:w];
}
- (void)tapFloat{[self showPanelBy:!self.show];}
- (CGFloat)sideW{return self.panel.bounds.size.width>=700?200:150;}
- (void)layout{
  if(!self.panel) return;
  CGFloat sw = self.win.bounds.size.width;
  CGFloat sh = self.win.bounds.size.height;
  CGFloat pw = MIN(sw * 0.82, 780);
  CGFloat ph = MIN(sh * 0.78, 500);
  if(pw < 300) pw = sw - 16;
  if(ph < 280) ph = sh - 16;
  CGFloat sideW = [self sideW];
  self.panel.frame = CGRectMake((sw - pw) / 2, (sh - ph) / 2, pw, ph);
  self.side.frame = CGRectMake(0, 0, sideW, ph);
  self.content.frame = CGRectMake(sideW, 0, pw - sideW, ph);
  self.closeBtn.frame = CGRectMake(pw - 48, 10, 36, 36);
  self.restoreBtn.frame = CGRectMake(10, ph - 52, sideW - 20, 38);
  if(self.sideScroll){
    self.sideScroll.frame = CGRectMake(0, 86, sideW, MAX(0, ph - 86 - 62));
    self.sideScroll.contentSize = CGSizeMake(sideW, self.menu.count * 44 + 12);
  }
  for(UIButton *b in self.sideBtns){
    b.frame = CGRectMake(10, b.frame.origin.y, sideW - 20, 36);
  }
}
- (void)makePanel{
  UIView *p=[[UIView alloc]init];
  p.backgroundColor=C(0x0B0B0D);p.layer.cornerRadius=20;p.layer.masksToBounds=YES;
  p.layer.borderWidth=1;p.layer.borderColor=C(0x26262A).CGColor;
  p.layer.shadowColor=UIColor.blackColor.CGColor;p.layer.shadowOpacity=0.45;p.layer.shadowRadius=24;
  p.hidden=YES;self.panel=p;[self.win addSubview:p];
  [self makeSide];
  self.content=[[UIView alloc]init];self.content.backgroundColor=C(0x0B0B0D);[p addSubview:self.content];
  UIButton *x=[UIButton buttonWithType:UIButtonTypeCustom];
  x.backgroundColor=C(0x1C1C1F);x.layer.cornerRadius=10;x.layer.masksToBounds=YES;
  [x setImage:S(@"xmark",15) forState:UIControlStateNormal];x.tintColor=UIColor.whiteColor;
  [x addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
  self.closeBtn=x;[p addSubview:x];
  UILabel *st=[[UILabel alloc]init];
  st.backgroundColor=[C(0x14532D)colorWithAlphaComponent:0.95];st.textColor=UIColor.whiteColor;
  st.font=[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];st.textAlignment=NSTextAlignmentCenter;
  st.layer.cornerRadius=12;st.layer.masksToBounds=YES;st.alpha=0;st.userInteractionEnabled=NO;
  self.status=st;[p addSubview:st];
  [self layout];
}
- (void)makeSide{
  UIView *s=[[UIView alloc]init];s.backgroundColor=C(0x0B0B0D);self.side=s;[self.panel addSubview:s];
  UILabel *t=[[UILabel alloc]initWithFrame:CGRectMake(16,14,150,24)];
  t.text=@"TIFFANY";t.textColor=UIColor.whiteColor;t.font=[UIFont systemFontOfSize:18 weight:UIFontWeightBlack];[s addSubview:t];
  UILabel *v=[[UILabel alloc]initWithFrame:CGRectMake(16,40,150,14)];
  v.text=@"LOCAL UI • v0.4";v.textColor=C(0x8E8E93);v.font=[UIFont systemFontOfSize:10 weight:UIFontWeightMedium];[s addSubview:v];
  UIView *dot=[[UIView alloc]initWithFrame:CGRectMake(16,62,8,8)];
  dot.backgroundColor=C(0x2EE66B);dot.layer.cornerRadius=4;[s addSubview:dot];
  UILabel *on=[[UILabel alloc]initWithFrame:CGRectMake(30,58,150,16)];
  on.text=@"Offline preview";on.textColor=C(0x2EE66B);on.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];[s addSubview:on];
  UIScrollView *ss=[[UIScrollView alloc]initWithFrame:CGRectMake(0,86,200,300)];
  ss.showsVerticalScrollIndicator=NO;[s addSubview:ss];self.sideScroll=ss;
  CGFloat y=6;
  for(NSInteger i=0;i<(NSInteger)self.menu.count;i++){
    UIButton *b=[UIButton buttonWithType:UIButtonTypeCustom];
    b.frame=CGRectMake(10,y,180,36);b.tag=i;b.layer.cornerRadius=9;b.layer.masksToBounds=YES;
    b.contentHorizontalAlignment=UIControlContentHorizontalAlignmentLeft;b.titleEdgeInsets=UIEdgeInsetsMake(0,12,0,0);
    [b setTitle:self.menu[i] forState:UIControlStateNormal];
    b.titleLabel.font=[UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [b addTarget:self action:@selector(sideTap:) forControlEvents:UIControlEventTouchUpInside];
    [ss addSubview:b];[self.sideBtns addObject:b];y+=44;
  }
  ss.contentSize=CGSizeMake(200,self.menu.count*44+12);
  UIButton *r=[UIButton buttonWithType:UIButtonTypeCustom];
  r.backgroundColor=[C(0x3B1114)colorWithAlphaComponent:0.55];r.layer.cornerRadius=10;
  r.layer.borderWidth=1.5;r.layer.borderColor=C(0xFF4D4D).CGColor;
  [r setTitle:@"Restore All" forState:UIControlStateNormal];
  [r setTitleColor:C(0xFF6B6B) forState:UIControlStateNormal];
  r.titleLabel.font=[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
  [r addTarget:self action:@selector(restoreAll) forControlEvents:UIControlEventTouchUpInside];
  self.restoreBtn=r;[s addSubview:r];
  [self sideStyles];
}
- (void)sideStyles{
  for(NSInteger i=0;i<(NSInteger)self.sideBtns.count;i++){
    UIButton *b=self.sideBtns[i];BOOL sel=(i==self.sec);
    b.backgroundColor=sel?C(0x3A2F10):[UIColor clearColor];
    [b setTitleColor:sel?C(0xFFD84D):C(0xE5E5EA) forState:UIControlStateNormal];
  }
}
- (void)sideTap:(UIButton*)b{self.sec=b.tag;self.q=@"";[self sideStyles];[self build];}
- (void)close{[self showPanelBy:NO];}
- (void)showPanelBy:(BOOL)show{
  if(!self.panel){[self makePanel];if(!self.panel)return;}
  self.show=show;self.panel.hidden=!show;
  if(show){[self layout];[self build];[self.win bringSubviewToFront:self.panel];[self.win bringSubviewToFront:self.floatBtn];}
}
- (void)toast:(NSString*)text{
  CGFloat pw=self.panel.bounds.size.width,ph=self.panel.bounds.size.height;
  self.status.text=text;self.status.frame=CGRectMake(pw/2-190,ph-58,380,38);
  [self.panel bringSubviewToFront:self.status];
  [UIView animateWithDuration:0.15 animations:^{self.status.alpha=1;}];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2.0*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    [UIView animateWithDuration:0.25 animations:^{self.status.alpha=0;}];
  });
}
- (NSString*)title{
  return @[@"Hero Skins",@"Recall Effects",@"Drone View",@"Elimination Effects",@"ESP",@"Aim Assist",@"Settings"][self.sec];
}
- (NSString*)heroName{return self.menu[self.sec];}
- (NSString*)key:(NSString*)skin{return [NSString stringWithFormat:@"TIFFANY_%ld_%@_%@",(long)self.sec,[self heroName],skin];}
- (void)build{
  for(UIView *v in [NSArray arrayWithArray:self.content.subviews])[v removeFromSuperview];
  self.grid=nil;self.gridBox=nil;self.search=nil;self.sub=nil;
  CGFloat cw=self.content.bounds.size.width,ch=self.content.bounds.size.height;
  if(cw<=0){cw=self.panel.bounds.size.width-[self sideW];ch=self.panel.bounds.size.height;}
  UILabel *t=[[UILabel alloc]initWithFrame:CGRectMake(18,10,cw-80,24)];
  t.text=[self title];t.textColor=UIColor.whiteColor;t.font=[UIFont systemFontOfSize:19 weight:UIFontWeightBold];
  [self.content addSubview:t];
  if(self.sec==2){[self buildDroneInContent:self.content width:cw height:ch];return;}
  if(self.sec==4){[self buildESPInContent:self.content width:cw height:ch];return;}
  if(self.sec==5){[self buildAimInContent:self.content width:cw height:ch];return;}
  if(self.sec==6){[self buildSettingsInContent:self.content width:cw height:ch];return;}
  UIView *box=[[UIView alloc]initWithFrame:CGRectMake(18,42,cw-36,38)];
  box.backgroundColor=C(0x1C1C1F);box.layer.cornerRadius=19;box.layer.masksToBounds=YES;[self.content addSubview:box];
  UIImageView *mag=[[UIImageView alloc]initWithImage:S(@"magnifyingglass",14)];
  mag.tintColor=C(0x98989F);mag.frame=CGRectMake(14,11,16,16);[box addSubview:mag];
  UITextField *f=[[UITextField alloc]initWithFrame:CGRectMake(38,2,cw-90,32)];
  f.text=self.q;f.textColor=UIColor.whiteColor;f.font=[UIFont systemFontOfSize:15];f.tintColor=C(0x2EE66B);
  f.clearButtonMode=UITextFieldViewModeWhileEditing;
  f.attributedPlaceholder=[[NSAttributedString alloc]initWithString:@"Search hero or skin..." attributes:@{NSForegroundColorAttributeName:C(0x98989F)}];
  [f addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
  [box addSubview:f];self.search=f;
  CGFloat gridY=108;
  UILabel *sub=[[UILabel alloc]initWithFrame:CGRectMake(18,gridY-22,cw-36,18)];
  sub.textColor=C(0xA1A1AA);sub.font=[UIFont systemFontOfSize:12];[self.content addSubview:sub];self.sub=sub;
  UIScrollView *gs=[[UIScrollView alloc]initWithFrame:CGRectMake(0,gridY,cw,ch-gridY-10)];
  gs.showsVerticalScrollIndicator=NO;[self.content addSubview:gs];self.grid=gs;
  self.gridBox=[[UIView alloc]initWithFrame:CGRectMake(0,0,cw,ch)];[gs addSubview:self.gridBox];
  [self fillGrid];
}
- (void)searchChanged:(UITextField*)f{
  self.q=f.text?:@"";
  [self fillGrid];
}
- (void)fillGrid{
  if(!self.gridBox)return;
  [self fillImported];
}
- (BOOL)isImportSection{return self.sec==0||self.sec==1||self.sec==3;}
- (NSString*)importFolder{
  NSString *name=@{@(0):@"Skins",@(1):@"Recall Effects",@(3):@"Elimination"}[@(self.sec)]?:@"Skins";
  NSString *base=[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES)firstObject];
  return [base stringByAppendingPathComponent:[NSString stringWithFormat:@"Tiffany/%@",name]];
}
- (NSArray*)importedFiles{
  NSString *dir=[self importFolder];
  [[NSFileManager defaultManager]createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSArray *files=[[NSFileManager defaultManager]contentsOfDirectoryAtPath:dir error:nil];
  return files?[files sortedArrayUsingSelector:@selector(compare:)]:@[];
}
- (void)fillImported{
  for(UIView *v in [NSArray arrayWithArray:self.gridBox.subviews])[v removeFromSuperview];
  NSMutableArray *list=[NSMutableArray array];
  for(NSString *f in [self importedFiles])
    if(!self.q.length||[[f lowercaseString]containsString:[self.q lowercaseString]])[list addObject:f];
  self.sub.text=[NSString stringWithFormat:@"%@ · %lu added",self.menu[self.sec],(unsigned long)list.count];
  CGFloat cw=self.gridBox.bounds.size.width;if(cw<=0)cw=self.content.bounds.size.width;if(cw<=0)cw=500;
  NSInteger cols=cw>=520?3:2;CGFloat pad=12,cardW=(cw-pad*(cols+1))/cols,cardH=176;
  NSInteger startIndex=0;
  if(self.sec==0){
    UIView *pack=[self makePackCardWithWidth:cardW height:cardH];
    pack.frame=CGRectMake(pad,8,cardW,cardH);
    [self.gridBox addSubview:pack];
    startIndex=1;
  }
  if(!list.count&&self.sec!=0){
    UILabel *e=[[UILabel alloc]initWithFrame:CGRectMake(20,54,cw-40,76)];
    e.numberOfLines=0;e.textAlignment=NSTextAlignmentCenter;e.font=[UIFont systemFontOfSize:14];
    e.textColor=C(0xA1A1AA);
    e.text=[NSString stringWithFormat:@"No %@ added yet.\nItems will appear here\nonce added from the server.",self.menu[self.sec]];
    [self.gridBox addSubview:e];
    self.gridBox.frame=CGRectMake(0,0,cw,160);self.grid.contentSize=self.gridBox.bounds.size;
    return;
  }
  for(NSInteger i=0;i<(NSInteger)list.count;i++){
    UIView *card=[self importCard:list[i] w:cardW h:cardH idx:i];
    NSInteger pos=i+startIndex;
    card.frame=CGRectMake(pad+(pos%cols)*(cardW+pad),8+(pos/cols)*(cardH+pad),cardW,cardH);
    [self.gridBox addSubview:card];
  }
  NSInteger totalItems=list.count+startIndex;
  CGFloat total=8+((totalItems+cols-1)/cols)*(cardH+pad)+8;
  self.gridBox.frame=CGRectMake(0,0,cw,total);self.grid.contentSize=CGSizeMake(cw,total);
}
- (UIView*)importCard:(NSString*)file w:(CGFloat)w h:(CGFloat)h idx:(NSInteger)idx{
  UIView *card=[[UIView alloc]init];
  card.backgroundColor=C(0x17171A);card.layer.cornerRadius=14;card.layer.masksToBounds=YES;
  card.layer.borderWidth=1;card.layer.borderColor=C(0x232329).CGColor;
  CGFloat side=MIN(76,w-24);
  UIView *prev=[[UIView alloc]initWithFrame:CGRectMake((w-side)/2,10,side,side)];
  prev.layer.cornerRadius=12;prev.layer.masksToBounds=YES;[card addSubview:prev];
  NSArray *pal=@[@[@(0x064E3B),@(0x065F46)],@[@(0x7C4A03),@(0xA16207)],@[@(0x6D0F1A),@(0x8F1626)]];
  NSArray *cols=pal[idx%3];
  CAGradientLayer *g=[CAGradientLayer layer];g.frame=prev.bounds;
  g.colors=@[(id)C([cols[0]unsignedIntValue]).CGColor,(id)C([cols[1]unsignedIntValue]).CGColor];
  g.startPoint=CGPointMake(0,0);g.endPoint=CGPointMake(1,1);[prev.layer addSublayer:g];
  NSString *path=[[self importFolder]stringByAppendingPathComponent:file];
  NSString *ext=file.pathExtension.lowercaseString;
  BOOL isImg=[@[@"png",@"jpg",@"jpeg",@"heic",@"gif"]containsObject:ext];
  UIImage *photo=isImg?[UIImage imageWithContentsOfFile:path]:nil;
  if(photo){
    UIImageView *iv=[[UIImageView alloc]initWithFrame:prev.bounds];
    iv.image=photo;iv.contentMode=UIViewContentModeScaleAspectFill;iv.clipsToBounds=YES;
    [prev addSubview:iv];
  }else{
    UIImage *im=S([ext isEqualToString:@"zip"]?@"archivebox.fill":@"doc.fill",30);
    if(im){
      UIImageView *iv=[[UIImageView alloc]initWithImage:im];
      iv.tintColor=UIColor.whiteColor;iv.contentMode=UIViewContentModeScaleAspectFit;
      iv.frame=CGRectMake(prev.bounds.size.width/2-18,prev.bounds.size.height/2-18,36,36);[prev addSubview:iv];
    }else{
      UILabel *gl=[[UILabel alloc]initWithFrame:prev.bounds];
      gl.text=@"✦";gl.textColor=UIColor.whiteColor;gl.textAlignment=NSTextAlignmentCenter;gl.font=[UIFont systemFontOfSize:30];[prev addSubview:gl];
    }
  }
  CGFloat nameY=10+side+8;
  UILabel *nm=[[UILabel alloc]initWithFrame:CGRectMake(12,nameY,w-24,19)];
  nm.text=file;nm.textColor=UIColor.whiteColor;nm.font=[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
  nm.textAlignment=NSTextAlignmentCenter;nm.lineBreakMode=NSLineBreakByTruncatingMiddle;[card addSubview:nm];
  NSDictionary *attr=[[NSFileManager defaultManager]attributesOfItemAtPath:path error:nil];
  double kb=attr?[attr[NSFileSize]doubleValue]/1024.0:0;
  NSString *szStr=kb<1024?[NSString stringWithFormat:@"%.0f KB",kb]:[NSString stringWithFormat:@"%.1f MB",kb/1024.0];
  UILabel *sb=[[UILabel alloc]initWithFrame:CGRectMake(12,nameY+20,w-24,15)];
  sb.textAlignment=NSTextAlignmentCenter;
  sb.text=[NSString stringWithFormat:@"%@ · %@",ext.length?ext.uppercaseString:@"FILE",szStr];
  sb.textColor=C(0x98989F);sb.font=[UIFont systemFontOfSize:11];[card addSubview:sb];
  BOOL applied=[[NSUserDefaults standardUserDefaults]boolForKey:[self key:file]];
  UIButton *ap=[UIButton buttonWithType:UIButtonTypeCustom];
  ap.frame=CGRectMake(10,h-42,w-20,32);ap.layer.cornerRadius=10;ap.layer.masksToBounds=YES;ap.tag=idx;
  [ap setTitle:applied?@"Applied ✓":@"Apply" forState:UIControlStateNormal];
  ap.titleLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightBold];
  ap.backgroundColor=applied?C(0x14532D):C(0x2ECC62);
  [ap setTitleColor:applied?C(0x2EE66B):C(0x06210F) forState:UIControlStateNormal];
  [ap addTarget:self action:@selector(applyTap:) forControlEvents:UIControlEventTouchUpInside];
  objc_setAssociatedObject(ap,@selector(applyTap:),file,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  [card addSubview:ap];
  return card;
}
- (void)applyTap:(UIButton*)b{
  NSString *name=objc_getAssociatedObject(b,@selector(applyTap:));if(!name)return;
  NSUserDefaults *d=[NSUserDefaults standardUserDefaults];
  for(NSString *f in [self importedFiles])[d removeObjectForKey:[self key:f]];
  [d setBool:YES forKey:[self key:name]];[d synchronize];
  UIImpactFeedbackGenerator *gen=[[UIImpactFeedbackGenerator alloc]initWithStyle:UIImpactFeedbackStyleLight];
  [gen prepare];[gen impactOccurred];
  [self fillGrid];
  [self toast:[NSString stringWithFormat:@"Applied: %@ — %@ (local preview)",[self heroName],name]];
}
- (void)buildDroneInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch{
  UIScrollView *sv=[[UIScrollView alloc]initWithFrame:CGRectMake(0,42,cw,ch-44)];
  sv.showsVerticalScrollIndicator=NO;sv.contentSize=CGSizeMake(cw,340);[content addSubview:sv];
  NSUserDefaults *d=[NSUserDefaults standardUserDefaults];
  UIView *enRow=[self settingsSwitchRowY:8 width:cw title:@"Enable Drone View" subtitle:@"Zoomed-out camera view" on:[d boolForKey:@"TIFFANY_drone_enable"] action:@selector(droneToggled:)];
  [sv addSubview:enRow];
  float zoom=[d objectForKey:@"TIFFANY_drone_zoom"]?[d floatForKey:@"TIFFANY_drone_zoom"]:1.6f;
  UIView *zRow=[[UIView alloc]initWithFrame:CGRectMake(18,74,cw-36,76)];
  zRow.backgroundColor=C(0x17171A);zRow.layer.cornerRadius=12;zRow.layer.masksToBounds=YES;[sv addSubview:zRow];
  UILabel *zt=[[UILabel alloc]initWithFrame:CGRectMake(14,8,cw-140,20)];
  zt.text=@"Camera Distance";zt.textColor=UIColor.whiteColor;zt.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];[zRow addSubview:zt];
  UILabel *zv=[[UILabel alloc]initWithFrame:CGRectMake(cw-36-104,8,90,20)];
  zv.tag=8804;zv.text=[NSString stringWithFormat:@"%.1fx",zoom];
  zv.textColor=C(0x2EE66B);zv.font=[UIFont systemFontOfSize:14 weight:UIFontWeightBold];zv.textAlignment=NSTextAlignmentRight;[zRow addSubview:zv];
  UISlider *zsl=[[UISlider alloc]initWithFrame:CGRectMake(16,40,cw-68,30)];
  zsl.minimumValue=1.0;zsl.maximumValue=3.0;zsl.value=zoom;
  zsl.minimumTrackTintColor=C(0x2ECC62);zsl.maximumTrackTintColor=C(0x3A3A3F);zsl.thumbTintColor=UIColor.whiteColor;
  [zsl addTarget:self action:@selector(droneZoomChanged:) forControlEvents:UIControlEventValueChanged];
  [zRow addSubview:zsl];
  float fov=[d objectForKey:@"TIFFANY_drone_fov"]?[d floatForKey:@"TIFFANY_drone_fov"]:75;
  UIView *fRow=[[UIView alloc]initWithFrame:CGRectMake(18,162,cw-36,76)];
  fRow.backgroundColor=C(0x17171A);fRow.layer.cornerRadius=12;fRow.layer.masksToBounds=YES;[sv addSubview:fRow];
  UILabel *ft2=[[UILabel alloc]initWithFrame:CGRectMake(14,8,cw-140,20)];
  ft2.text=@"Camera FOV";ft2.textColor=UIColor.whiteColor;ft2.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];[fRow addSubview:ft2];
  UILabel *fv2=[[UILabel alloc]initWithFrame:CGRectMake(cw-36-104,8,90,20)];
  fv2.tag=8805;fv2.text=[NSString stringWithFormat:@"%ld",(long)lround(fov)];
  fv2.textColor=C(0x2EE66B);fv2.font=[UIFont systemFontOfSize:14 weight:UIFontWeightBold];fv2.textAlignment=NSTextAlignmentRight;[fRow addSubview:fv2];
  UISlider *fsl2=[[UISlider alloc]initWithFrame:CGRectMake(16,40,cw-68,30)];
  fsl2.minimumValue=60;fsl2.maximumValue=100;fsl2.value=fov;
  fsl2.minimumTrackTintColor=C(0x2ECC62);fsl2.maximumTrackTintColor=C(0x3A3A3F);fsl2.thumbTintColor=UIColor.whiteColor;
  [fsl2 addTarget:self action:@selector(droneFovChanged:) forControlEvents:UIControlEventValueChanged];
  [fRow addSubview:fsl2];
  UILabel *note=[[UILabel alloc]initWithFrame:CGRectMake(18,250,cw-36,36)];
  note.numberOfLines=2;note.text=@"Drone distance is stored locally as a preference on this device.";
  note.textColor=C(0x98989F);note.font=[UIFont systemFontOfSize:11];[sv addSubview:note];
}
- (void)droneToggled:(UISwitch*)sw{
  [[NSUserDefaults standardUserDefaults]setBool:sw.on forKey:@"TIFFANY_drone_enable"];
  [[NSUserDefaults standardUserDefaults]synchronize];
}
- (void)droneZoomChanged:(UISlider*)sl{
  [[NSUserDefaults standardUserDefaults]setFloat:sl.value forKey:@"TIFFANY_drone_zoom"];
  [[NSUserDefaults standardUserDefaults]synchronize];
  UILabel *v=(UILabel*)[sl.superview viewWithTag:8804];
  if([v isKindOfClass:[UILabel class]])v.text=[NSString stringWithFormat:@"%.1fx",sl.value];
}
- (void)droneFovChanged:(UISlider*)sl{
  [[NSUserDefaults standardUserDefaults]setFloat:sl.value forKey:@"TIFFANY_drone_fov"];
  [[NSUserDefaults standardUserDefaults]synchronize];
  UILabel *v=(UILabel*)[sl.superview viewWithTag:8805];
  if([v isKindOfClass:[UILabel class]])v.text=[NSString stringWithFormat:@"%ld",(long)lround(sl.value)];
}
- (void)buildESPInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch{
  UIScrollView *sv=[[UIScrollView alloc]initWithFrame:CGRectMake(0,42,cw,ch-44)];
  sv.showsVerticalScrollIndicator=NO;sv.contentSize=CGSizeMake(cw,440);[content addSubview:sv];
  NSUserDefaults *d=[NSUserDefaults standardUserDefaults];
  NSArray *titles=@[@"Enable ESP",@"Box ESP",@"Name ESP",@"Health Bar",@"Distance",@"Snaplines"];
  NSArray *subs=@[@"Master ESP switch",@"Draw box around heroes",@"Show hero names",@"Show HP bar above heroes",@"Show distance in meters",@"Draw lines from screen edge"];
  NSArray *keys=@[@"TIFFANY_esp_enable",@"TIFFANY_esp_box",@"TIFFANY_esp_name",@"TIFFANY_esp_health",@"TIFFANY_esp_distance",@"TIFFANY_esp_lines"];
  for(NSInteger i=0;i<(NSInteger)titles.count;i++){
    BOOL on=[d objectForKey:keys[i]]==nil?(i!=0):[d boolForKey:keys[i]];
    UIView *row=[self settingsSwitchRowY:8+i*66 width:cw title:titles[i] subtitle:subs[i] on:on action:@selector(espToggled:)];
    for(UIView *v in row.subviews)if([v isKindOfClass:[UISwitch class]])v.tag=i;
    [sv addSubview:row];
  }
  UILabel *note=[[UILabel alloc]initWithFrame:CGRectMake(18,410,cw-36,20)];
  note.text=@"Local toggles — saved on this device.";
  note.textColor=C(0x98989F);note.font=[UIFont systemFontOfSize:11];[sv addSubview:note];
}
- (void)espToggled:(UISwitch*)sw{
  NSArray *keys=@[@"TIFFANY_esp_enable",@"TIFFANY_esp_box",@"TIFFANY_esp_name",@"TIFFANY_esp_health",@"TIFFANY_esp_distance",@"TIFFANY_esp_lines"];
  if(sw.tag<0||sw.tag>=(NSInteger)keys.count)return;
  [[NSUserDefaults standardUserDefaults]setBool:sw.on forKey:keys[sw.tag]];
  [[NSUserDefaults standardUserDefaults]synchronize];
}
- (void)buildAimInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch{
  UIScrollView *sv=[[UIScrollView alloc]initWithFrame:CGRectMake(0,42,cw,ch-44)];
  sv.showsVerticalScrollIndicator=NO;sv.contentSize=CGSizeMake(cw,470);[content addSubview:sv];
  NSUserDefaults *d=[NSUserDefaults standardUserDefaults];
  UIView *masterRow=[self settingsSwitchRowY:8 width:cw title:@"Enable Aim Assist" subtitle:@"Master aim assist switch" on:[d boolForKey:@"TIFFANY_aim_enable"] action:@selector(aimToggled:)];
  for(UIView *v in masterRow.subviews)if([v isKindOfClass:[UISwitch class]])v.tag=0;
  [sv addSubview:masterRow];
  float fov=[d objectForKey:@"TIFFANY_aim_fov"]?[d floatForKey:@"TIFFANY_aim_fov"]:120;
  UIView *fovRow=[[UIView alloc]initWithFrame:CGRectMake(18,74,cw-36,76)];
  fovRow.backgroundColor=C(0x17171A);fovRow.layer.cornerRadius=12;fovRow.layer.masksToBounds=YES;[sv addSubview:fovRow];
  UILabel *ft=[[UILabel alloc]initWithFrame:CGRectMake(14,8,cw-140,20)];
  ft.text=@"Aim FOV";ft.textColor=UIColor.whiteColor;ft.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];[fovRow addSubview:ft];
  UILabel *fv=[[UILabel alloc]initWithFrame:CGRectMake(cw-36-104,8,90,20)];
  fv.tag=8802;fv.text=[NSString stringWithFormat:@"%ld",(long)lround(fov)];
  fv.textColor=C(0x2EE66B);fv.font=[UIFont systemFontOfSize:14 weight:UIFontWeightBold];fv.textAlignment=NSTextAlignmentRight;[fovRow addSubview:fv];
  UISlider *fsl=[[UISlider alloc]initWithFrame:CGRectMake(16,40,cw-68,30)];
  fsl.minimumValue=50;fsl.maximumValue=300;fsl.value=fov;
  fsl.minimumTrackTintColor=C(0x2ECC62);fsl.maximumTrackTintColor=C(0x3A3A3F);fsl.thumbTintColor=UIColor.whiteColor;
  [fsl addTarget:self action:@selector(aimFovChanged:) forControlEvents:UIControlEventValueChanged];
  [fovRow addSubview:fsl];
  float smooth=[d objectForKey:@"TIFFANY_aim_smooth"]?[d floatForKey:@"TIFFANY_aim_smooth"]:8;
  UIView *smRow=[[UIView alloc]initWithFrame:CGRectMake(18,162,cw-36,76)];
  smRow.backgroundColor=C(0x17171A);smRow.layer.cornerRadius=12;smRow.layer.masksToBounds=YES;[sv addSubview:smRow];
  UILabel *st=[[UILabel alloc]initWithFrame:CGRectMake(14,8,cw-140,20)];
  st.text=@"Smoothness";st.textColor=UIColor.whiteColor;st.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];[smRow addSubview:st];
  UILabel *svv=[[UILabel alloc]initWithFrame:CGRectMake(cw-36-104,8,90,20)];
  svv.tag=8803;svv.text=[NSString stringWithFormat:@"%ld",(long)lround(smooth)];
  svv.textColor=C(0x2EE66B);svv.font=[UIFont systemFontOfSize:14 weight:UIFontWeightBold];svv.textAlignment=NSTextAlignmentRight;[smRow addSubview:svv];
  UISlider *ssl=[[UISlider alloc]initWithFrame:CGRectMake(16,40,cw-68,30)];
  ssl.minimumValue=1;ssl.maximumValue=20;ssl.value=smooth;
  ssl.minimumTrackTintColor=C(0x2ECC62);ssl.maximumTrackTintColor=C(0x3A3A3F);ssl.thumbTintColor=UIColor.whiteColor;
  [ssl addTarget:self action:@selector(aimSmoothChanged:) forControlEvents:UIControlEventValueChanged];
  [smRow addSubview:ssl];
  UIView *partRow=[[UIView alloc]initWithFrame:CGRectMake(18,250,cw-36,66)];
  partRow.backgroundColor=C(0x17171A);partRow.layer.cornerRadius=12;partRow.layer.masksToBounds=YES;[sv addSubview:partRow];
  UILabel *pt=[[UILabel alloc]initWithFrame:CGRectMake(14,6,cw-64,18)];
  pt.text=@"Target Part";pt.textColor=UIColor.whiteColor;pt.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];[partRow addSubview:pt];
  UISegmentedControl *seg=[[UISegmentedControl alloc]initWithItems:@[@"Head",@"Body",@"Feet"]];
  seg.frame=CGRectMake(14,28,cw-64,32);
  seg.tintColor=C(0x2ECC62);
  seg.selectedSegmentIndex=[d objectForKey:@"TIFFANY_aim_part"]?[d integerForKey:@"TIFFANY_aim_part"]:0;
  [seg addTarget:self action:@selector(aimPartChanged:) forControlEvents:UIControlEventValueChanged];
  [partRow addSubview:seg];
  BOOL vis=[d objectForKey:@"TIFFANY_aim_visible"]==nil?YES:[d boolForKey:@"TIFFANY_aim_visible"];
  UIView *visRow=[self settingsSwitchRowY:328 width:cw title:@"Visible Check" subtitle:@"Only lock visible heroes" on:vis action:@selector(aimToggled:)];
  for(UIView *v in visRow.subviews)if([v isKindOfClass:[UISwitch class]])v.tag=1;
  [sv addSubview:visRow];
  UIView *fireRow=[self settingsSwitchRowY:394 width:cw title:@"Fire Button Only" subtitle:@"Aim only while holding fire button" on:[d boolForKey:@"TIFFANY_aim_fire"] action:@selector(aimToggled:)];
  for(UIView *v in fireRow.subviews)if([v isKindOfClass:[UISwitch class]])v.tag=2;
  [sv addSubview:fireRow];
}
- (void)aimToggled:(UISwitch*)sw{
  NSArray *keys=@[@"TIFFANY_aim_enable",@"TIFFANY_aim_visible",@"TIFFANY_aim_fire"];
  if(sw.tag<0||sw.tag>=(NSInteger)keys.count)return;
  [[NSUserDefaults standardUserDefaults]setBool:sw.on forKey:keys[sw.tag]];
  [[NSUserDefaults standardUserDefaults]synchronize];
}
- (void)aimFovChanged:(UISlider*)sl{
  [[NSUserDefaults standardUserDefaults]setFloat:sl.value forKey:@"TIFFANY_aim_fov"];
  [[NSUserDefaults standardUserDefaults]synchronize];
  UILabel *v=(UILabel*)[sl.superview viewWithTag:8802];
  if([v isKindOfClass:[UILabel class]])v.text=[NSString stringWithFormat:@"%ld",(long)lround(sl.value)];
}
- (void)aimSmoothChanged:(UISlider*)sl{
  [[NSUserDefaults standardUserDefaults]setFloat:sl.value forKey:@"TIFFANY_aim_smooth"];
  [[NSUserDefaults standardUserDefaults]synchronize];
  UILabel *v=(UILabel*)[sl.superview viewWithTag:8803];
  if([v isKindOfClass:[UILabel class]])v.text=[NSString stringWithFormat:@"%ld",(long)lround(sl.value)];
}
- (void)aimPartChanged:(UISegmentedControl*)sc{
  [[NSUserDefaults standardUserDefaults]setInteger:sc.selectedSegmentIndex forKey:@"TIFFANY_aim_part"];
  [[NSUserDefaults standardUserDefaults]synchronize];
}
- (UIView*)settingsSwitchRowY:(CGFloat)y width:(CGFloat)cw title:(NSString*)title subtitle:(NSString*)subtitle on:(BOOL)on action:(SEL)sel{
  UIView *row=[[UIView alloc]initWithFrame:CGRectMake(18,y,cw-36,58)];
  row.backgroundColor=C(0x17171A);row.layer.cornerRadius=12;row.layer.masksToBounds=YES;
  UILabel *t=[[UILabel alloc]initWithFrame:CGRectMake(14,8,cw-110,20)];
  t.text=title;t.textColor=UIColor.whiteColor;t.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];[row addSubview:t];
  UILabel *s=[[UILabel alloc]initWithFrame:CGRectMake(14,30,cw-110,16)];
  s.text=subtitle;s.textColor=C(0x98989F);s.font=[UIFont systemFontOfSize:11];[row addSubview:s];
  UISwitch *sw=[[UISwitch alloc]initWithFrame:CGRectMake(cw-36-65,14,51,31)];
  sw.on=on;sw.onTintColor=C(0x2ECC62);
  [sw addTarget:self action:sel forControlEvents:UIControlEventValueChanged];
  [row addSubview:sw];
  return row;
}
- (void)buildSettingsInContent:(UIView*)content width:(CGFloat)cw height:(CGFloat)ch{
  UIScrollView *sv=[[UIScrollView alloc]initWithFrame:CGRectMake(0,42,cw,ch-44)];
  sv.showsVerticalScrollIndicator=NO;sv.contentSize=CGSizeMake(cw,470);[content addSubview:sv];
  NSUserDefaults *d=[NSUserDefaults standardUserDefaults];
  [sv addSubview:[self settingsSwitchRowY:8 width:cw title:@"Streamer Mode" subtitle:@"ON = icon hidden · 3-finger double-tap shows icon" on:[d boolForKey:@"TIFFANY_streamer"] action:@selector(streamerToggled:)]];
  BOOL haptics=[d objectForKey:@"TIFFANY_haptics"]==nil?YES:[d boolForKey:@"TIFFANY_haptics"];
  [sv addSubview:[self settingsSwitchRowY:74 width:cw title:@"Haptic on Apply" subtitle:@"Light tap when an item is applied" on:haptics action:@selector(hapticsToggled:)]];
  float opacity=[d objectForKey:@"TIFFANY_panel_opacity"]?[d floatForKey:@"TIFFANY_panel_opacity"]:1.0f;
  if(self.panel)self.panel.alpha=opacity;
  UIView *opRow=[[UIView alloc]initWithFrame:CGRectMake(18,140,cw-36,76)];
  opRow.backgroundColor=C(0x17171A);opRow.layer.cornerRadius=12;opRow.layer.masksToBounds=YES;[sv addSubview:opRow];
  UILabel *ot=[[UILabel alloc]initWithFrame:CGRectMake(14,8,cw-140,20)];
  ot.text=@"Panel Opacity";ot.textColor=UIColor.whiteColor;ot.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];[opRow addSubview:ot];
  UILabel *ov=[[UILabel alloc]initWithFrame:CGRectMake(cw-36-104,8,90,20)];
  ov.tag=8801;ov.text=[NSString stringWithFormat:@"%ld%%",(long)lround(opacity*100)];
  ov.textColor=C(0x2EE66B);ov.font=[UIFont systemFontOfSize:14 weight:UIFontWeightBold];ov.textAlignment=NSTextAlignmentRight;[opRow addSubview:ov];
  UISlider *osl=[[UISlider alloc]initWithFrame:CGRectMake(16,40,cw-68,30)];
  osl.minimumValue=0.8;osl.maximumValue=1.0;osl.value=opacity;
  osl.minimumTrackTintColor=C(0x2ECC62);osl.maximumTrackTintColor=C(0x3A3A3F);osl.thumbTintColor=UIColor.whiteColor;
  [osl addTarget:self action:@selector(opacityChanged:) forControlEvents:UIControlEventValueChanged];
  [opRow addSubview:osl];
  UILabel *lh=[[UILabel alloc]initWithFrame:CGRectMake(18,232,cw-36,16)];
  lh.text=@"LICENSE KEY";lh.textColor=C(0x98989F);lh.font=[UIFont systemFontOfSize:12 weight:UIFontWeightBold];[sv addSubview:lh];
  NSString *saved=[d stringForKey:@"TIFFANY_license_key"];
  UITextField *lf=[[UITextField alloc]initWithFrame:CGRectMake(18,252,cw-36,44)];
  lf.backgroundColor=C(0x17171A);lf.layer.cornerRadius=10;lf.layer.masksToBounds=YES;
  lf.layer.borderWidth=1;lf.layer.borderColor=C(0x2EE66B).CGColor;
  lf.textColor=UIColor.whiteColor;lf.font=[UIFont systemFontOfSize:15];lf.tintColor=C(0x2EE66B);
  lf.autocapitalizationType=UITextAutocapitalizationTypeNone;lf.autocorrectionType=UITextAutocorrectionTypeNo;
  lf.clearButtonMode=UITextFieldViewModeWhileEditing;
  lf.attributedPlaceholder=[[NSAttributedString alloc]initWithString:@"Enter license key (8+ characters)" attributes:@{NSForegroundColorAttributeName:C(0x98989F)}];
  UIView *pad=[[UIView alloc]initWithFrame:CGRectMake(0,0,12,44)];lf.leftView=pad;lf.leftViewMode=UITextFieldViewModeAlways;
  if(saved){lf.text=saved;lf.secureTextEntry=YES;}
  self.licenseField=lf;[sv addSubview:lf];
  UIButton *act=[UIButton buttonWithType:UIButtonTypeCustom];
  act.frame=CGRectMake(18,306,cw-36,40);act.layer.cornerRadius=10;act.layer.masksToBounds=YES;
  act.backgroundColor=C(0x2ECC62);
  [act setTitle:saved?@"Activated ✓":@"Activate Key" forState:UIControlStateNormal];
  [act setTitleColor:C(0x06210F) forState:UIControlStateNormal];
  act.titleLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightBold];
  [act addTarget:self action:@selector(activateLicenseTapped:) forControlEvents:UIControlEventTouchUpInside];
  [sv addSubview:act];
  UILabel *lst=[[UILabel alloc]initWithFrame:CGRectMake(18,352,cw-36,18)];
  lst.font=[UIFont systemFontOfSize:12];
  if(saved){lst.text=@"Key saved on this device";lst.textColor=C(0x2EE66B);}
  self.licenseStatus=lst;[sv addSubview:lst];
  UILabel *note=[[UILabel alloc]initWithFrame:CGRectMake(18,378,cw-36,44)];
  note.numberOfLines=2;note.font=[UIFont systemFontOfSize:11];note.textColor=C(0x98989F);
  note.text=@"Local check only. Streamer Mode hides the floating icon — double-tap with 3 fingers to bring it back.";
  [sv addSubview:note];
}
- (void)streamerToggled:(UISwitch*)sw{
  [[NSUserDefaults standardUserDefaults]setBool:sw.on forKey:@"TIFFANY_streamer"];
  [[NSUserDefaults standardUserDefaults]synchronize];
  self.floatBtn.hidden=sw.on;
  [self toast:sw.on?@"Streamer Mode ON — icon hidden":@"Streamer Mode OFF — icon shown"];
}
- (void)hapticsToggled:(UISwitch*)sw{
  [[NSUserDefaults standardUserDefaults]setBool:sw.on forKey:@"TIFFANY_haptics"];
  [[NSUserDefaults standardUserDefaults]synchronize];
}
- (void)opacityChanged:(UISlider*)sl{
  [[NSUserDefaults standardUserDefaults]setFloat:sl.value forKey:@"TIFFANY_panel_opacity"];
  [[NSUserDefaults standardUserDefaults]synchronize];
  if(self.panel)self.panel.alpha=sl.value;
  UILabel *ov=(UILabel*)[sl.superview viewWithTag:8801];
  if([ov isKindOfClass:[UILabel class]])ov.text=[NSString stringWithFormat:@"%ld%%",(long)lround(sl.value*100)];
}
- (void)activateLicenseTapped:(UIButton*)btn{
  NSString *k=[(self.licenseField.text?:@"")stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
  if(k.length>=8){
    [[NSUserDefaults standardUserDefaults]setObject:k forKey:@"TIFFANY_license_key"];
    [[NSUserDefaults standardUserDefaults]synchronize];
    self.licenseField.secureTextEntry=YES;
    [btn setTitle:@"Activated ✓" forState:UIControlStateNormal];
    self.licenseStatus.text=@"License activated ✓ (local)";
    self.licenseStatus.textColor=C(0x2EE66B);
  }else{
    self.licenseStatus.text=@"Invalid key — enter at least 8 characters.";
    self.licenseStatus.textColor=C(0xFF6B6B);
  }
}
- (UIView*)makePackCardWithWidth:(CGFloat)w height:(CGFloat)h{
  UIView *card=[[UIView alloc]init];
  card.backgroundColor=C(0x17171A);card.layer.cornerRadius=14;card.layer.masksToBounds=YES;
  card.layer.borderWidth=1;card.layer.borderColor=C(0x232329).CGColor;
  CGFloat side=MIN(76,w-24);
  UIView *prev=[[UIView alloc]initWithFrame:CGRectMake((w-side)/2,10,side,side)];
  prev.layer.cornerRadius=12;prev.layer.masksToBounds=YES;[card addSubview:prev];
  CAGradientLayer *g=[CAGradientLayer layer];g.frame=prev.bounds;
  g.colors=@[(id)C(0x064E3B).CGColor,(id)C(0x065F46).CGColor];
  g.startPoint=CGPointMake(0,0);g.endPoint=CGPointMake(1,1);[prev.layer addSublayer:g];
  UIImage *im=S(@"sparkles",30);
  if(im){
    UIImageView *iv=[[UIImageView alloc]initWithImage:im];
    iv.tintColor=UIColor.whiteColor;iv.contentMode=UIViewContentModeScaleAspectFit;
    iv.frame=CGRectMake(prev.bounds.size.width/2-18,prev.bounds.size.height/2-18,36,36);[prev addSubview:iv];
  }
  CGFloat nameY=10+side+8;
  UILabel *nm=[[UILabel alloc]initWithFrame:CGRectMake(12,nameY,w-24,19)];
  nm.text=@"Alucard — Star Wars";nm.textColor=UIColor.whiteColor;nm.font=[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
  nm.textAlignment=NSTextAlignmentCenter;nm.lineBreakMode=NSLineBreakByTruncatingMiddle;[card addSubview:nm];
  UILabel *sb=[[UILabel alloc]initWithFrame:CGRectMake(12,nameY+20,w-24,15)];
  sb.textAlignment=NSTextAlignmentCenter;
  sb.text=@"by Toji · ZIP pack";sb.textColor=C(0x98989F);sb.font=[UIFont systemFontOfSize:11];[card addSubview:sb];
  BOOL applied=[[NSUserDefaults standardUserDefaults]boolForKey:[self key:@"Alucard Star Wars"]];
  CGFloat btnW=(w-24)/2;
  UIButton *ap=[UIButton buttonWithType:UIButtonTypeCustom];
  ap.frame=CGRectMake(10,h-42,btnW,32);ap.layer.cornerRadius=10;ap.layer.masksToBounds=YES;
  [ap setTitle:applied?@"Applied ✓":@"Apply" forState:UIControlStateNormal];
  ap.titleLabel.font=[UIFont systemFontOfSize:14 weight:UIFontWeightBold];
  ap.backgroundColor=applied?C(0x14532D):C(0x2ECC62);
  [ap setTitleColor:applied?C(0x2EE66B):C(0x06210F) forState:UIControlStateNormal];
  [ap addTarget:self action:@selector(packApplyTapped:) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:ap];
  UIButton *rs=[UIButton buttonWithType:UIButtonTypeCustom];
  rs.frame=CGRectMake(14+btnW,h-42,btnW,32);rs.layer.cornerRadius=10;rs.layer.masksToBounds=YES;
  rs.backgroundColor=C(0x1C1C1F);
  rs.layer.borderWidth=1.5;rs.layer.borderColor=C(0xFF4D4D).CGColor;
  [rs setTitle:@"Restore" forState:UIControlStateNormal];
  [rs setTitleColor:C(0xFF6B6B) forState:UIControlStateNormal];
  rs.titleLabel.font=[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
  [rs addTarget:self action:@selector(packRestoreTapped:) forControlEvents:UIControlEventTouchUpInside];
  [card addSubview:rs];
  return card;
}
- (void)packApplyTapped:(UIButton*)btn{
  (void)btn;
  [self downloadAndApplyPack];
}
- (void)packRestoreTapped:(UIButton*)btn{
  (void)btn;
  [[NSUserDefaults standardUserDefaults]removeObjectForKey:[self key:@"Alucard Star Wars"]];
  [[NSUserDefaults standardUserDefaults]synchronize];
  [self toast:@"Restoring original skin..."];
  [self restorePackFiles];
  [self fillGrid];
}
- (NSString*)packRelativePath:(NSString*)name{
  NSArray *comps=[name pathComponents];
  NSUInteger start=0;
  for(NSUInteger i=0;i<comps.count;i++){
    if([comps[i] isEqualToString:@"ios"]){start=i+1;break;}
  }
  if(start==0&&comps.count>1)start=1;
  if(start>=comps.count)return nil;
  NSArray *rel=[comps subarrayWithRange:NSMakeRange(start,comps.count-start)];
  for(NSString *c in rel)if([c isEqualToString:@".."])return nil;
  return [NSString pathWithComponents:rel];
}
- (BOOL)extractPackAtPath:(NSString*)zipPath toFolder:(NSString*)destDir error:(NSString**)outErr{
  NSData *zip=[NSData dataWithContentsOfFile:zipPath];
  if(!zip){if(outErr)*outErr=@"Pack file not found";return NO;}
  const uint8_t *bytes=(const uint8_t*)zip.bytes;
  NSUInteger len=zip.length;
  if(len<22){if(outErr)*outErr=@"Invalid zip file";return NO;}
  NSInteger eocd=-1;
  NSUInteger scanStart=len>66000?len-66000:0;
  for(NSInteger i=(NSInteger)len-22;i>=(NSInteger)scanStart;i--){
    if(bytes[i]==0x50&&bytes[i+1]==0x4b&&bytes[i+2]==0x05&&bytes[i+3]==0x06){eocd=i;break;}
  }
  if(eocd<0){if(outErr)*outErr=@"Invalid zip file mila — download check karo";return NO;}
  uint16_t total=(uint16_t)(bytes[eocd+10]|(bytes[eocd+11]<<8));
  uint32_t cdOffset=(uint32_t)(bytes[eocd+16]|(bytes[eocd+17]<<8)|(bytes[eocd+18]<<16)|((uint32_t)bytes[eocd+19]<<24));
  NSUInteger p=cdOffset;
  NSFileManager *fm=[NSFileManager defaultManager];
  [fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:nil];
  for(uint32_t n=0;n<total;n++){
    if(p+46>len)break;
    if(!(bytes[p]==0x50&&bytes[p+1]==0x4b&&bytes[p+2]==0x01&&bytes[p+3]==0x02))break;
    uint16_t method=(uint16_t)(bytes[p+10]|(bytes[p+11]<<8));
    uint32_t compSize=(uint32_t)(bytes[p+20]|(bytes[p+21]<<8)|(bytes[p+22]<<16)|((uint32_t)bytes[p+23]<<24));
    uint32_t uncompSize=(uint32_t)(bytes[p+24]|(bytes[p+25]<<8)|(bytes[p+26]<<16)|((uint32_t)bytes[p+27]<<24));
    uint16_t nameLen=(uint16_t)(bytes[p+28]|(bytes[p+29]<<8));
    uint16_t extraLen=(uint16_t)(bytes[p+30]|(bytes[p+31]<<8));
    uint16_t commentLen=(uint16_t)(bytes[p+32]|(bytes[p+33]<<8));
    uint32_t localOff=(uint32_t)(bytes[p+42]|(bytes[p+43]<<8)|(bytes[p+44]<<16)|((uint32_t)bytes[p+45]<<24));
    NSString *name=[[NSString alloc]initWithBytes:bytes+p+46 length:nameLen encoding:NSUTF8StringEncoding];
    p+=46+nameLen+extraLen+commentLen;
    if(!name||[name hasSuffix:@"/"])continue;
    NSString *rel=[self packRelativePath:name];
    if(!rel)continue;
    if(localOff+30>len)continue;
    const uint8_t *lp=bytes+localOff;
    if(!(lp[0]==0x50&&lp[1]==0x4b&&lp[2]==0x03&&lp[3]==0x04))continue;
    uint16_t lNameLen=(uint16_t)(lp[26]|(lp[27]<<8));
    uint16_t lExtraLen=(uint16_t)(lp[28]|(lp[29]<<8));
    const uint8_t *data=lp+30+lNameLen+lExtraLen;
    NSData *fileData=nil;
    if(method==0){
      fileData=[NSData dataWithBytes:data length:compSize];
    }else if(method==8){
      NSMutableData *out=[NSMutableData dataWithLength:uncompSize];
      z_stream strm;memset(&strm,0,sizeof(strm));
      if(inflateInit2(&strm,-MAX_WBITS)!=Z_OK)continue;
      strm.next_in=(Bytef*)data;strm.avail_in=(uInt)compSize;
      strm.next_out=(Bytef*)out.mutableBytes;strm.avail_out=(uInt)uncompSize;
      int r=inflate(&strm,Z_FINISH);
      NSUInteger produced=(NSUInteger)strm.total_out;
      inflateEnd(&strm);
      if(r!=Z_STREAM_END&&r!=Z_OK){if(outErr)*outErr=@"Extract failed";return NO;}
      [out setLength:produced];
      fileData=out;
    }else{
      continue;
    }
    NSString *dest=[destDir stringByAppendingPathComponent:rel];
    [fm createDirectoryAtPath:[dest stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    if([fm fileExistsAtPath:dest])[fm removeItemAtPath:dest error:nil];
    [fileData writeToFile:dest atomically:YES];
  }
  return YES;
}
- (NSString*)findGameAssetsRoot{
  NSFileManager *fm=[NSFileManager defaultManager];
  NSArray *bases=@[
    [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES)firstObject],
    [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,NSUserDomainMask,YES)firstObject],
    [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory,NSUserDomainMask,YES)firstObject],
    [NSBundle mainBundle].bundlePath,
  ];
  NSArray *probes=@[@"Art/ios/h/hero_alucard_skin.unity3d",@"ios/Art/ios/h/hero_alucard_skin.unity3d"];
  for(NSString *base in bases){
    if(!base)continue;
    for(NSString *probe in probes){
      NSString *probePath=[base stringByAppendingPathComponent:probe];
      if([fm fileExistsAtPath:probePath]){
        NSString *root=[[[probePath stringByDeletingLastPathComponent]stringByDeletingLastPathComponent]stringByDeletingLastPathComponent];
        root=[root stringByDeletingLastPathComponent];
        if([root rangeOfString:@"TiffanyPacks"].location==NSNotFound)return root;
      }
    }
    NSUInteger baseDepth=[base componentsSeparatedByString:@"/"].count;
    NSMutableArray *queue=[NSMutableArray arrayWithObject:base];
    for(NSUInteger qi=0;qi<queue.count&&qi<20000;qi++){
      NSString *dir=queue[qi];
      NSArray *items=[fm contentsOfDirectoryAtPath:dir error:nil];
      for(NSString *item in items){
        if([item isEqualToString:@"TiffanyPacks"]||[item isEqualToString:@"TiffanyBackup"]||[item isEqualToString:@"Tiffany"])continue;
        NSString *full=[dir stringByAppendingPathComponent:item];
        BOOL isDir=NO;
        if(![fm fileExistsAtPath:full isDirectory:&isDir]||!isDir)continue;
        if([item isEqualToString:@"Art"]){
          NSString *iosDir=[full stringByAppendingPathComponent:@"ios"];
          BOOL iosIsDir=NO;
          if([fm fileExistsAtPath:iosDir isDirectory:&iosIsDir]&&iosIsDir){
            NSString *root=[full stringByDeletingLastPathComponent];
            if([root rangeOfString:@"TiffanyPacks"].location==NSNotFound)return root;
          }
        }
        if([full componentsSeparatedByString:@"/"].count<baseDepth+6)[queue addObject:full];
      }
    }
  }
  return nil;
}
- (NSInteger)replacePackFilesFromDir:(NSString*)packDir gameRoot:(NSString*)root{
  NSFileManager *fm=[NSFileManager defaultManager];
  NSString *docs=[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES)firstObject];
  NSString *backupBase=[docs stringByAppendingPathComponent:@"TiffanyBackup"];
  NSDirectoryEnumerator *en=[fm enumeratorAtPath:packDir];
  NSInteger replaced=0;
  NSString *rel;
  while((rel=[en nextObject])){
    NSString *src=[packDir stringByAppendingPathComponent:rel];
    BOOL isDir=NO;
    if(![fm fileExistsAtPath:src isDirectory:&isDir]||isDir)continue;
    NSString *dest=[root stringByAppendingPathComponent:rel];
    if([fm fileExistsAtPath:dest]){
      NSString *bak=[backupBase stringByAppendingPathComponent:rel];
      [fm createDirectoryAtPath:[bak stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
      if([fm fileExistsAtPath:bak])[fm removeItemAtPath:bak error:nil];
      [fm copyItemAtPath:dest toPath:bak error:nil];
    }
    [fm createDirectoryAtPath:[dest stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
    if([fm fileExistsAtPath:dest])[fm removeItemAtPath:dest error:nil];
    if([fm copyItemAtPath:src toPath:dest error:nil])replaced++;
  }
  return replaced;
}
- (void)restorePackFiles{
  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT,0),^{
    NSFileManager *fm=[NSFileManager defaultManager];
    NSString *docs=[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES)firstObject];
    NSString *backupBase=[docs stringByAppendingPathComponent:@"TiffanyBackup"];
    if(![fm fileExistsAtPath:backupBase]){
      dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"Backup nahi mila — pehle Apply karo"]; });
      return;
    }
    NSString *root=[self findGameAssetsRoot];
    if(!root||[root rangeOfString:@"TiffanyPacks"].location!=NSNotFound){
      dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"Game assets folder nahi mila"]; });
      return;
    }
    NSDirectoryEnumerator *en=[fm enumeratorAtPath:backupBase];
    NSString *rel;
    while((rel=[en nextObject])){
      NSString *src=[backupBase stringByAppendingPathComponent:rel];
      BOOL isDir=NO;
      if(![fm fileExistsAtPath:src isDirectory:&isDir]||isDir)continue;
      NSString *dest=[root stringByAppendingPathComponent:rel];
      [fm createDirectoryAtPath:[dest stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
      if([fm fileExistsAtPath:dest])[fm removeItemAtPath:dest error:nil];
      [fm copyItemAtPath:src toPath:dest error:nil];
    }
    [fm removeItemAtPath:backupBase error:nil];
    dispatch_async(dispatch_get_main_queue(),^{
      [self fillGrid];
      [self toast:@"Skin pack restored ✓"];
    });
  });
}
- (void)applyExtractedPack:(NSString*)extractDir{
  dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT,0),^{
    NSString *root=[self findGameAssetsRoot];
    if(!root||[root rangeOfString:@"TiffanyPacks"].location!=NSNotFound){
      dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"Game assets folder nahi mila"]; });
      return;
    }
    NSInteger replaced=[self replacePackFilesFromDir:extractDir gameRoot:root];
    if(replaced<=0){
      dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"Apply failed — 0 files replaced (game folder locked?)"]; });
      return;
    }
    [[NSUserDefaults standardUserDefaults]setBool:YES forKey:[self key:@"Alucard Star Wars"]];
    [[NSUserDefaults standardUserDefaults]synchronize];
    dispatch_async(dispatch_get_main_queue(),^{
      [self fillGrid];
      [self toast:[NSString stringWithFormat:@"Skin applied ✓ (%ld files replaced)",(long)replaced]];
    });
  });
}
- (void)downloadAndApplyPack{
  NSString *docs=[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES)firstObject];
  NSString *packsDir=[docs stringByAppendingPathComponent:@"TiffanyPacks"];
  [[NSFileManager defaultManager]createDirectoryAtPath:packsDir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *zipPath=[packsDir stringByAppendingPathComponent:@"alucard.zip"];
  NSString *extractDir=[packsDir stringByAppendingPathComponent:@"AlucardStarWars"];
  NSString *marker=[extractDir stringByAppendingPathComponent:@"Art/ios/h/hero_alucard_skin.unity3d"];
  if([[NSFileManager defaultManager]fileExistsAtPath:marker]){
    [self toast:@"Applying skin pack..."];
    [self applyExtractedPack:extractDir];
    return;
  }
  [self toast:@"Downloading skin pack from GitHub..."];
  NSURL *url=[NSURL URLWithString:kTiffanyPackURL];
  NSURLSessionDownloadTask *task=[[NSURLSession sharedSession]downloadTaskWithURL:url completionHandler:^(NSURL *location,NSURLResponse *response,NSError *error){
    if([response isKindOfClass:[NSHTTPURLResponse class]]){
      NSInteger sc=((NSHTTPURLResponse*)response).statusCode;
      if(sc!=200){
        dispatch_async(dispatch_get_main_queue(),^{ [self toast:[NSString stringWithFormat:@"Download failed (HTTP %ld) — GitHub par zip check karo",(long)sc]]; });
        return;
      }
    }
    if(error||!location){
      dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"Download failed — internet ya GitHub URL check karo"]; });
      return;
    }
    NSFileManager *fm=[NSFileManager defaultManager];
    if([fm fileExistsAtPath:zipPath])[fm removeItemAtPath:zipPath error:nil];
    BOOL ok=[fm copyItemAtURL:location toURL:[NSURL fileURLWithPath:zipPath] error:nil];
    if(!ok){
      dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"Pack save failed"]; });
      return;
    }
    NSData *head=[NSData dataWithContentsOfFile:zipPath options:NSDataReadingMappedIfSafe error:nil];
    const uint8_t *hb=(const uint8_t*)head.bytes;
    if(!head||head.length<4||hb[0]!=0x50||hb[1]!=0x4b){
      dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"GitHub se zip nahi mila — Skins/Alucard_Star_Wars.zip upload check karo"]; });
      return;
    }
    dispatch_async(dispatch_get_main_queue(),^{ [self toast:@"Extracting skin pack..."]; });
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT,0),^{
      [[NSFileManager defaultManager]removeItemAtPath:extractDir error:nil];
      NSString *errDesc=nil;
      BOOL ex=[self extractPackAtPath:zipPath toFolder:extractDir error:&errDesc];
      if(!ex){
        dispatch_async(dispatch_get_main_queue(),^{ [self toast:errDesc?:@"Extract failed"]; });
        return;
      }
      [self applyExtractedPack:extractDir];
    });
  }];
  [task resume];
}
- (void)restoreAll{
  NSUserDefaults *d=[NSUserDefaults standardUserDefaults];
  for(NSString *k in [d dictionaryRepresentation].allKeys)if([k hasPrefix:@"TIFFANY_"])[d removeObjectForKey:k];
  [d synchronize];self.panel.alpha=1;
  [self restorePackFiles];
  [self fillGrid];[self toast:@"Restored all previews"];
}
@end

__attribute__((constructor))
static void TiffanyInit(void){
  NSLog(@"[TIFFANY] Dylib loaded — LOCAL UI v0.4");
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
    [[Tiff shared] install];
  });
}
