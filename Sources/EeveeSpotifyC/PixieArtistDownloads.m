#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import "../../NativeDownloads/src/Public/AudioProbeUI.h"
#import "include/Tweak.h"

// The artist download button is implemented by the Pixie native-downloads companion. The glass
// artist header hosts it in Eevee's action row, so Eevee only forwards to the companion's exports.
void EeveePixieUpdateArtistDownloads(UIView *header, UIButton *externalButton) {
    static void (*update)(UIView *, UIButton *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ update = dlsym(RTLD_DEFAULT, "SAPUpdateArtistDownloadsExternal"); });
    if (update) update(header, externalButton);
    else if (externalButton && !externalButton.isHidden) externalButton.hidden = YES;
}

NSString *EeveePixieArtistURIForHeader(UIView *header) {
    static NSString *(*resolve)(UIView *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ resolve = dlsym(RTLD_DEFAULT, "SAPArtistURIForHeader"); });
    return resolve ? resolve(header) : nil;
}

// Tells the Pixie companion that this Eevee lists the download manager in its own settings.
__attribute__((visibility("default"))) BOOL EeveePixieDownloadsRowProvided(void) { return YES; }

static UIViewController *(*PixieDownloadsFactory(void))(void) {
    static UIViewController *(*make)(void);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ make = dlsym(RTLD_DEFAULT, "SAPCreateDownloadsSettings"); });
    return make;
}

// Observe the already-loaded companion. Never dlopen/retry a module for logging.
NSString *EeveePixieStartupSummary(void) {
    void *factory=dlsym(RTLD_DEFAULT,"SAPCreateDownloadsSettings");
    NSDictionary *(*report)(void)=dlsym(RTLD_DEFAULT,"SAPStartupReport");
    if(report) {
        NSDictionary *status=report();
        NSString *state=status[@"state"]?:@"unknown",*version=status[@"version"]?:@"unknown";
        if(!factory)return [NSString stringWithFormat:@"[ERROR] Pixie %@: settings entry point missing",version];
        return [NSString stringWithFormat:@"%@Pixie %@: bootstrap=%@",[state isEqual:@"complete"]?@"":@"[ERROR] ",version,state];
    }
    if(factory)return @"Pixie loaded: bootstrap status unavailable (older companion)";
    for(uint32_t i=0;i<_dyld_image_count();i++) {
        const char *name=_dyld_get_image_name(i);
        if(name && [[NSString stringWithUTF8String:name].lastPathComponent isEqual:@"SpotifyAudioProbe.dylib"])
            return @"[ERROR] Pixie library loaded but settings entry point missing";
    }
    NSString *frameworks=NSBundle.mainBundle.privateFrameworksPath;
    if(frameworks && [NSFileManager.defaultManager fileExistsAtPath:[frameworks stringByAppendingPathComponent:@"SpotifyAudioProbe.dylib"]])
        return @"[ERROR] Pixie library bundled but not loaded";
    return @"Pixie not bundled (optional module)";
}

BOOL EeveePixieDownloadsAvailable(void) { return PixieDownloadsFactory() != NULL; }

// Same public action as Settings > Manage downloads. Validate the optional
// companion's class method before sending it the NSInteger action.
static Method songDownloadAction(void) {
    Class cls = NSClassFromString(@"SAPSettingsActions");
    Method method = cls ? class_getClassMethod(cls, @selector(perform:)) : NULL;
    const char *signature = method ? method_getTypeEncoding(method) : NULL;
    return signature && strcmp(signature, "v24@0:8q16") == 0 ? method : NULL;
}

BOOL EeveePixieSongActionAvailable(void) { return songDownloadAction() != NULL; }

void EeveeLocalFilesLookup(NSString *method, NSString *value, void (^completion)(NSString *)) {
    void (*lookup)(NSString *, NSString *, void (^)(NSString *)) = dlsym(RTLD_DEFAULT, "SAPLocalFilesLookup");
    if (lookup) lookup(method, value, completion);
    else dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
}

static Method selectedSongAction(void) {
    Class cls = NSClassFromString(@"SAPSettingsActions");
    Method method = cls ? class_getClassMethod(cls, @selector(downloadSongWithURI:title:)) : NULL;
    const char *signature = method ? method_getTypeEncoding(method) : NULL;
    return signature && strcmp(signature, "v32@0:8@16@24") == 0 ? method : NULL;
}

BOOL EeveePixieSelectedSongAvailable(void) { return selectedSongAction() != NULL; }

BOOL EeveePixieDownloadSelectedSong(NSString *uri, NSString *title) {
    Method method = selectedSongAction();
    if (!NSThread.isMainThread || !method || uri.length != 36 || ![uri hasPrefix:@"spotify:track:"]) return NO;
    NSCharacterSet *invalid = [NSCharacterSet characterSetWithCharactersInString:
                                 @"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"].invertedSet;
    if ([uri rangeOfCharacterFromSet:invalid options:0 range:NSMakeRange(14, 22)].location != NSNotFound) return NO;
    Class cls = NSClassFromString(@"SAPSettingsActions");
    ((void (*)(Class, SEL, NSString *, NSString *))method_getImplementation(method))
        (cls, @selector(downloadSongWithURI:title:), uri, title);
    return YES;
}

BOOL EeveePixieShowSongDownload(void) {
    Method method = songDownloadAction();
    if (!NSThread.isMainThread || !method) return NO;
    Class cls = NSClassFromString(@"SAPSettingsActions");
    ((void (*)(Class, SEL, SAPSettingsAction))method_getImplementation(method))
        (cls, @selector(perform:), SAPSettingsDownload);
    return YES;
}

UIViewController *EeveePixieMakeDownloadsController(void) {
    UIViewController *(*make)(void) = PixieDownloadsFactory();
    return make ? make() : nil;
}

void EeveePixieFetchLyricsMetadata(NSString *trackURI, void (^completion)(NSDictionary *)) {
    // Resolve per call: Eevee may have initialized before the optional companion.
    void (*fetch)(NSString *,void (^)(NSDictionary *))=dlsym(RTLD_DEFAULT,"SAPFetchOfflineLyricsMetadata");
    // Without the companion nothing was asked, which is not a definite miss.
    if(fetch)fetch(trackURI,completion);else completion(@{@"unavailable":@YES});
}

dispatch_block_t EeveePixieReadDownloadedTrackURIs(void (^completion)(NSArray<NSString *> *)) {
    dispatch_block_t (*fetch)(void (^)(NSArray<NSString *> *, NSString *)) = dlsym(RTLD_DEFAULT, "SAPFetchDownloadedTrackURIs");
    if (!fetch) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil); });
        return nil;
    }
    return fetch(^(NSArray<NSString *> *tracks, NSString *error) { completion(error ? nil : tracks); });
}

void EeveePixieObserveDownloadCompletion(BOOL enabled) {
    void (*observe)(BOOL) = dlsym(RTLD_DEFAULT, "SAPNativeDownloadCompletionSetActive");
    if (observe) observe(enabled);
}
