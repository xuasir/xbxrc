#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <Carbon/Carbon.h>
#import <SystemConfiguration/SystemConfiguration.h>

typedef int32_t (*XbxDesktopCallback)(const void *, uint32_t, int32_t, int32_t, uint32_t);

@interface XbxDesktopEvents : NSObject
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic) const void *context;
@property(nonatomic) XbxDesktopCallback callback;
@property(nonatomic, strong) id monitor;
@property(nonatomic, strong) NSTimer *timer;
@property(nonatomic, strong) NSMutableArray *observers;
@property(nonatomic) EventHotKeyRef hotkey;
@property(nonatomic) EventHandlerRef hotkeyHandler;
@property(nonatomic) SCDynamicStoreRef store;
@property(nonatomic) CFRunLoopSourceRef networkSource;
@property(nonatomic) BOOL capturing;
@property(nonatomic) BOOL stopped;
@end

static uint8_t virtualKey(unsigned short code) {
    // macOS hardware keyCode → Xbox Windows virtual-key；布局字符由远端系统解释。
    static const uint8_t keys[128] = {
        [0]=65,[1]=83,[2]=68,[3]=70,[4]=72,[5]=71,[6]=90,[7]=88,[8]=67,[9]=86,[11]=66,
        [12]=81,[13]=87,[14]=69,[15]=82,[16]=89,[17]=84,[18]=49,[19]=50,[20]=51,[21]=52,[22]=54,[23]=53,
        [24]=187,[25]=57,[26]=55,[27]=189,[28]=56,[29]=48,[30]=221,[31]=79,[32]=85,[33]=219,[34]=73,[35]=80,
        [36]=13,[37]=76,[38]=74,[39]=222,[40]=75,[41]=186,[42]=220,[43]=188,[44]=191,[45]=78,[46]=77,[47]=190,
        [48]=9,[49]=32,[50]=192,[51]=8,[53]=27,[54]=91,[55]=91,[56]=16,[57]=20,[58]=18,[59]=17,[60]=16,[61]=18,[62]=17,
        [65]=110,[67]=106,[69]=107,[71]=144,[75]=111,[76]=13,[78]=109,[81]=187,[82]=96,[83]=97,[84]=98,[85]=99,[86]=100,[87]=101,[88]=102,[89]=103,[91]=104,[92]=105,
        [96]=116,[97]=117,[98]=118,[99]=114,[100]=119,[101]=120,[103]=122,[109]=121,[111]=123,[114]=45,[115]=36,[116]=33,[117]=46,[118]=115,[119]=35,[120]=113,[121]=34,[122]=112,[123]=37,[124]=39,[125]=40,[126]=38,
    };
    return code < 128 ? keys[code] : 0;
}

static OSStatus hotkeyHandler(EventHandlerCallRef next, EventRef event, void *user) {
    (void)next; (void)event;
    XbxDesktopEvents *host = (__bridge XbxDesktopEvents *)user;
    if (!host.stopped) host.callback(host.context, 1, 0, 0, 0);
    return noErr;
}
static void networkChanged(SCDynamicStoreRef store, CFArrayRef keys, void *user) {
    (void)store; (void)keys;
    XbxDesktopEvents *host = (__bridge XbxDesktopEvents *)user;
    if (!host.stopped) host.callback(host.context, 4, 0, 0, 0);
}

@implementation XbxDesktopEvents
- (void)setCapture:(BOOL)capture {
    if ((self.stopped && capture) || self.capturing == capture) return;
    self.capturing = capture;
    CGAssociateMouseAndMouseCursorPosition(!capture);
    if (capture) CGDisplayHideCursor(kCGDirectMainDisplay);
    else CGDisplayShowCursor(kCGDirectMainDisplay);
}
- (void)stop {
    self.stopped = YES;
    [self setCapture:NO];
    if (self.monitor) [NSEvent removeMonitor:self.monitor];
    self.monitor = nil;
    [self.timer invalidate]; self.timer = nil;
    for (id token in self.observers) {
        [NSNotificationCenter.defaultCenter removeObserver:token];
        [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:token];
    }
    [self.observers removeAllObjects];
    if (self.hotkey) UnregisterEventHotKey(self.hotkey);
    if (self.hotkeyHandler) RemoveEventHandler(self.hotkeyHandler);
    if (self.networkSource) { CFRunLoopRemoveSource(CFRunLoopGetMain(), self.networkSource, kCFRunLoopCommonModes); CFRelease(self.networkSource); self.networkSource = NULL; }
    if (self.store) { CFRelease(self.store); self.store = NULL; }
}
@end

void *xbx_desktop_start(void *webview, const void *context, XbxDesktopCallback callback) {
    NSCAssert(NSThread.isMainThread, @"desktop events require main thread");
    XbxDesktopEvents *host = [XbxDesktopEvents new];
    host.window = ((__bridge WKWebView *)webview).window;
    host.context = context; host.callback = callback; host.observers = [NSMutableArray new];
    EventTypeSpec event = { kEventClassKeyboard, kEventHotKeyPressed };
    EventHandlerRef handler = NULL; EventHotKeyRef hotkey = NULL;
    OSStatus status = InstallEventHandler(GetApplicationEventTarget(), hotkeyHandler, 1, &event, (__bridge void *)host, &handler);
    if (status == noErr) status = RegisterEventHotKey(46, controlKey | shiftKey, (EventHotKeyID){ 'XBXm', 1 }, GetApplicationEventTarget(), 0, &hotkey);
    if (status != noErr) { if (handler) RemoveEventHandler(handler); return NULL; }
    host.hotkeyHandler = handler; host.hotkey = hotkey;
    __weak XbxDesktopEvents *weakHost = host;
    NSEventMask mask = NSEventMaskKeyDown | NSEventMaskKeyUp | NSEventMaskFlagsChanged | NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged | NSEventMaskOtherMouseDragged | NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp | NSEventMaskRightMouseDown | NSEventMaskRightMouseUp | NSEventMaskOtherMouseDown | NSEventMaskOtherMouseUp | NSEventMaskScrollWheel;
    host.monitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *event) {
        XbxDesktopEvents *current = weakHost;
        if (!current || current.stopped || !current.window.isKeyWindow || event.window != current.window) return event;
        uint32_t kind; int32_t x = 0, y = 0;
        if (event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp || event.type == NSEventTypeFlagsChanged) {
            x = virtualKey(event.keyCode);
            y = (event.modifierFlags & (NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagCommand)) != 0;
            if (!x) return event;
            if (event.type == NSEventTypeFlagsChanged) {
                NSEventModifierFlags flag = x == 16 ? NSEventModifierFlagShift : x == 17 ? NSEventModifierFlagControl : x == 18 ? NSEventModifierFlagOption : x == 20 ? NSEventModifierFlagCapsLock : NSEventModifierFlagCommand;
                kind = (event.modifierFlags & flag) ? 10 : 11;
            } else { kind = event.type == NSEventTypeKeyDown ? 10 : 11; }
        } else if (event.type == NSEventTypeScrollWheel) {
            kind = 13; x = (int32_t)llround(-event.scrollingDeltaX * 120.0); y = (int32_t)llround(-event.scrollingDeltaY * 120.0);
        } else {
            kind = 12; x = (int32_t)llround(event.deltaX); y = (int32_t)llround(event.deltaY);
        }
        return current.callback(current.context, kind, x, y, (uint32_t)NSEvent.pressedMouseButtons) ? nil : event;
    }];
    for (NSString *name in @[NSWorkspaceWillSleepNotification, NSWorkspaceDidWakeNotification]) {
        id observer = [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            (void)note;
            XbxDesktopEvents *current = weakHost;
            if (current && !current.stopped) current.callback(current.context, [name isEqualToString:NSWorkspaceWillSleepNotification] ? 2 : 3, 0, 0, 0);
        }];
        [host.observers addObject:observer];
    }
    for (NSString *name in @[NSProcessInfoThermalStateDidChangeNotification, NSProcessInfoPowerStateDidChangeNotification]) {
        id observer = [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            (void)note;
            XbxDesktopEvents *current = weakHost;
            if (!current || current.stopped) return;
            current.callback(current.context, 5, (int32_t)NSProcessInfo.processInfo.thermalState, 0, 0);
            current.callback(current.context, 6, NSProcessInfo.processInfo.lowPowerModeEnabled, 0, 0);
        }];
        [host.observers addObject:observer];
    }
    SCDynamicStoreContext scContext = {0, (__bridge void *)host, NULL, NULL, NULL};
    host.store = SCDynamicStoreCreate(NULL, CFSTR("xbxrc-streaming"), networkChanged, &scContext);
    if (host.store) {
        NSArray *keys = @[@"State:/Network/Global/IPv4", @"State:/Network/Global/IPv6"];
        NSArray *patterns = @[@"State:/Network/Interface/.*/Link"];
        SCDynamicStoreSetNotificationKeys(host.store, (__bridge CFArrayRef)keys, (__bridge CFArrayRef)patterns);
        host.networkSource = SCDynamicStoreCreateRunLoopSource(NULL, host.store, 0);
        if (host.networkSource) CFRunLoopAddSource(CFRunLoopGetMain(), host.networkSource, kCFRunLoopCommonModes);
    }
    callback(context, 5, (int32_t)NSProcessInfo.processInfo.thermalState, 0, 0);
    callback(context, 6, NSProcessInfo.processInfo.lowPowerModeEnabled, 0, 0);
    return (__bridge_retained void *)host;
}
void xbx_desktop_active(void *token, int32_t active) {
    XbxDesktopEvents *host = (__bridge XbxDesktopEvents *)token;
    void (^apply)(void) = ^{
        if (host.stopped) return;
        [host.timer invalidate]; host.timer = nil;
        if (active) {
            __weak XbxDesktopEvents *weakHost = host;
            host.timer = [NSTimer timerWithTimeInterval:0.008 repeats:YES block:^(NSTimer *timer) {
                (void)timer;
                XbxDesktopEvents *current = weakHost;
                if (current && !current.stopped) current.callback(current.context, 20, 0, 0, 0);
            }];
            [NSRunLoop.mainRunLoop addTimer:host.timer forMode:NSRunLoopCommonModes];
        }
    };
    if (NSThread.isMainThread) apply(); else dispatch_async(dispatch_get_main_queue(), apply);
}
void xbx_desktop_capture(void *token, int32_t capture) {
    XbxDesktopEvents *host = (__bridge XbxDesktopEvents *)token;
    if (NSThread.isMainThread) [host setCapture:capture != 0];
    else dispatch_async(dispatch_get_main_queue(), ^{ [host setCapture:capture != 0]; });
}
void xbx_desktop_stop(void *token) {
    XbxDesktopEvents *host = (__bridge_transfer XbxDesktopEvents *)token;
    if (NSThread.isMainThread) [host stop];
    else dispatch_sync(dispatch_get_main_queue(), ^{ [host stop]; });
}
