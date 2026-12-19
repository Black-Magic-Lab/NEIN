#import <CommonCrypto/CommonDigest.h>
#import <UIKit/UIKit.h>

// LINE 26.19.0 sometimes cold-starts on the default stylesheet while the
// theme list still shows the owned theme as applied. Reloading it seconds
// later only reskins screens created afterwards, so the reload runs at
// didFinishLaunching, before the first window shows. The manager exposes no
// account-level selection, so the last applied theme is remembered app-local,
// together with a digest of LINE's own saved-stylesheet file: if LINE rewrote
// that file (another theme, account switch), the memory no longer applies.

static NSString *const NEINThemeProductKey = @"NEINRestoreThemeProductID";
static NSString *const NEINThemeDigestKey = @"NEINRestoreThemeSavedDigest";
// The active theme after the launch check; nil until the manager was ready.
static NSString *NEINThemeAfterLaunch;

static id NEINThemeManager(void) {
    Class cls = NSClassFromString(@"_TtC17LineSharedUITheme17StylesheetManager");
    if (![cls respondsToSelector:@selector(sharedManager)]) return nil;
    return [cls performSelector:@selector(sharedManager)];
}

static id NEINThemeObject(id target, SEL selector) {
    Method method = class_getInstanceMethod(object_getClass(target), selector);
    if (!NEINMethodHasType(method, "@", 2, NULL, NULL)) return nil;
    return ((id (*)(id, SEL))method_getImplementation(method))(target, selector);
}

// productID of the active stylesheet, @"" for the default one, nil when the
// manager or the stylesheet's shape is not what 26.19.0 has.
static NSString *NEINActiveThemeID(id manager) {
    id sheet = NEINThemeObject(manager, @selector(currentStylesheet));
    if (!sheet) return nil;
    SEL flag = @selector(isDefaultStylesheet);
    Method method = class_getInstanceMethod(object_getClass(sheet), flag);
    if (!NEINMethodHasType(method, "B", 2, NULL, NULL) &&
        !NEINMethodHasType(method, "c", 2, NULL, NULL)) return nil;
    if (((BOOL (*)(id, SEL))method_getImplementation(method))(sheet, flag)) {
        return @"";
    }
    id product = NEINThemeObject(sheet, @selector(productID));
    return [product isKindOfClass:NSString.class] && [product length] ? product : nil;
}

static NSString *NEINSavedThemeDigest(id manager) {
    NSURL *url = NEINThemeObject(manager, @selector(savedCurrentStylesheetURL));
    NSData *data = [url isKindOfClass:NSURL.class] && url.isFileURL
        ? [NSData dataWithContentsOfURL:url] : nil;
    if (!data) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    return [[NSData dataWithBytes:digest length:sizeof digest]
        base64EncodedStringWithOptions:0];
}

static void NEINRestoreThemeIfReverted(void) {
    if (NEINThemeAfterLaunch) return;  // one check per process
    id manager = NEINThemeManager();
    NSString *active = NEINActiveThemeID(manager);
    NSURL *root = NEINThemeObject(manager, @selector(stylesheetsRootURL));
    if (!active || ![root isKindOfClass:NSURL.class]) return;  // not ready yet
    NEINThemeAfterLaunch = active;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *remembered = [defaults stringForKey:NEINThemeProductKey];
    if (active.length || !remembered.length ||
        [remembered containsString:@"/"] || [remembered containsString:@".."]) return;
    NSString *digest = NEINSavedThemeDigest(manager);
    if (!digest || ![digest isEqualToString:[defaults stringForKey:NEINThemeDigestKey]]) return;
    NSURL *file = [[root URLByAppendingPathComponent:remembered isDirectory:YES]
        URLByAppendingPathComponent:@"theme.json"];
    if (![NSFileManager.defaultManager fileExistsAtPath:file.path]) return;
    SEL load = NSSelectorFromString(@"loadAndApplyStylesheetFrom:resourceBundle:");
    Method method = class_getInstanceMethod(object_getClass(manager), load);
    if (!NEINMethodHasType(method, "@", 4, "@", "@")) {
        NSLog(@"[NEINThemeRestore] Stylesheet loader missing or changed; restore unavailable");
        return;
    }
    ((id (*)(id, SEL, NSURL *, NSBundle *))method_getImplementation(method))(
        manager, load, file, NSBundle.mainBundle);
    NEINThemeAfterLaunch = NEINActiveThemeID(manager) ?: @"";
}

// Leaving the foreground is the last quiet moment before a swipe-kill.
static void NEINRememberActiveTheme(void) {
    id manager = NEINThemeManager();
    NSString *active = NEINActiveThemeID(manager);
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (active.length) {
        NSString *digest = NEINSavedThemeDigest(manager);
        if (!digest) return;
        [defaults setObject:active forKey:NEINThemeProductKey];
        [defaults setObject:digest forKey:NEINThemeDigestKey];
    } else if (active && NEINThemeAfterLaunch.length) {
        // Default now but themed after launch: the user picked the default.
        // Default at both points is the reverted state, so the memory stays.
        [defaults removeObjectForKey:NEINThemeProductKey];
        [defaults removeObjectForKey:NEINThemeDigestKey];
    }
}

static void NEINInstallThemeRestore(void) {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSOperationQueue *main = NSOperationQueue.mainQueue;
    for (NSNotificationName name in @[UIApplicationDidFinishLaunchingNotification,
                                      UIApplicationDidBecomeActiveNotification]) {
        [center addObserverForName:name object:nil queue:main
                        usingBlock:^(NSNotification *note) {
            (void)note;
            NEINRestoreThemeIfReverted();
        }];
    }
    [center addObserverForName:UIApplicationWillResignActiveNotification object:nil
                         queue:main usingBlock:^(NSNotification *note) {
        (void)note;
        NEINRememberActiveTheme();
    }];
}
