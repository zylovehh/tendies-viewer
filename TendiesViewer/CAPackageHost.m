//
//  CAPackageHost.m
//  Camlo · 开幕
//

#import "CAPackageHost.h"
#import <dlfcn.h>

// 查看器适配（2026-12-21 质检修复）：私有常量与私有类一律运行时动态查找，
// 不再 extern 链接。老系统不导出这些符号时，链接期引用会在启动时 dyld 崩；
// 动态查找找不到就返回失败，调用方走静态封面。下面两个 @interface 只是
// 让编译器认得 selector，消息都发给 NSClassFromString 取到的类对象。

@interface CAState : NSObject
@property (nonatomic, copy) NSString *name;
@end

@interface CAPackage : NSObject
+ (nullable instancetype)packageWithContentsOfURL:(NSURL *)url
                                             type:(NSString *)type
                                          options:(nullable NSDictionary *)options
                                            error:(NSError **)error;
@property (nullable, readonly) CALayer *rootLayer;
@property (readonly, getter=isGeometryFlipped) BOOL geometryFlipped;
@end

@interface CALayer (CamloCAStateLookup)
- (nullable CAState *)stateWithName:(NSString *)name;
@end

@interface CAStateController : NSObject
- (instancetype)initWithLayer:(CALayer *)layer;
- (void)setInitialStatesOfLayer:(CALayer *)layer;
- (void)setState:(nullable CAState *)state ofLayer:(CALayer *)layer transitionSpeed:(float)speed;
- (void)cancelTimers;
@end

static NSError *CamloCAHostError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:@"com.tendies.viewer.preview"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: description ?: @"画布加载失败"}];
}

static NSString * _Nullable CamloPackageTypeConstant(const char *symbolName) {
    void *symbol = dlsym(RTLD_DEFAULT, symbolName);
    if (!symbol) {
        return nil;
    }
    NSString *value = *(NSString * __strong *)symbol;
    return [value isKindOfClass:[NSString class]] && value.length > 0 ? value : nil;
}

static Class _Nullable CamloPackageClass(void) {
    return NSClassFromString(@"CAPackage");
}

static Class _Nullable CamloStateControllerClass(void) {
    return NSClassFromString(@"CAStateController");
}

// KVC 白名单：keyPath 来自壁纸包数据，只许写图层几何/透明这类数值属性。
// 白名单之外的路径直接拒绝，非法路径进 KVC 会抛 NSUnknownKeyException，
// Swift 侧接不住必崩。新增合法路径往这个集合里加，别放开成任意路径。
static BOOL CamloIsSafeKeyPath(NSString *keyPath) {
    static NSSet<NSString *> *allowed;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSSet setWithArray:@[
            @"position.x", @"position.y", @"position.z",
            @"bounds.origin.x", @"bounds.origin.y",
            @"bounds.size.width", @"bounds.size.height",
            @"anchorPoint.x", @"anchorPoint.y",
            @"opacity", @"cornerRadius", @"borderWidth",
            @"zPosition", @"contentsScale",
            // 属性组包靠 speed/timeOffset 覆盖开关环境动画
            // （息屏 speed 0、锁屏 speed 1），不放行的话写不进去、
            // 锁屏环境动画一直停在息屏的 0。
            @"speed", @"timeOffset",
            @"transform.rotation", @"transform.rotation.x",
            @"transform.rotation.y", @"transform.rotation.z",
            @"transform.scale", @"transform.scale.x",
            @"transform.scale.y", @"transform.scale.z",
            @"transform.scale.xy",
            @"transform.translation.x", @"transform.translation.y",
            @"transform.translation.z",
        ]];
    });
    return keyPath.length > 0 && [allowed containsObject:keyPath];
}

static CGSize CamloReadDocumentSize(NSURL *url, CALayer *rootLayer) {
    CGSize boundsSize = rootLayer.bounds.size;
    if (boundsSize.width > 1.0 && boundsSize.height > 1.0) {
        return boundsSize;
    }

    BOOL isDirectory = NO;
    [[NSFileManager defaultManager] fileExistsAtPath:url.path isDirectory:&isDirectory];
    if (isDirectory) {
        NSURL *indexURL = [url URLByAppendingPathComponent:@"index.xml"];
        NSDictionary *indexPlist = [NSDictionary dictionaryWithContentsOfURL:indexURL];
        if ([indexPlist isKindOfClass:[NSDictionary class]]) {
            double docW = [indexPlist[@"documentWidth"] doubleValue];
            double docH = [indexPlist[@"documentHeight"] doubleValue];
            if (docW > 1.0 && docH > 1.0) {
                return CGSizeMake((CGFloat)docW, (CGFloat)docH);
            }
        }
    }

    return CGSizeMake(390.0, 844.0);
}

@interface CamloCAStageController ()
@property (nonatomic, strong) CAPackage *package;
@property (nonatomic, strong, readwrite) CALayer *rootLayer;
@property (nonatomic, assign, readwrite) CGSize documentSize;
@property (nonatomic, assign, readwrite) BOOL isGeometryFlipped;
@property (nonatomic, strong, nullable) CAStateController *primaryController;
@property (nonatomic, strong) NSMapTable<CALayer *, CAStateController *> *sublayerControllers;
@end

@implementation CamloCAStageController

- (nullable instancetype)initWithPackageURL:(NSURL *)url
                                      error:(NSError * _Nullable * _Nullable)outError {
    self = [super init];
    if (!self) {
        return nil;
    }

    _sublayerControllers = [NSMapTable weakToStrongObjectsMapTable];

    if (!url || !url.isFileURL) {
        if (outError) {
            *outError = CamloCAHostError(1001, @"画布路径不对");
        }
        return nil;
    }

    BOOL isDirectory = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:url.path isDirectory:&isDirectory]) {
        if (outError) {
            *outError = CamloCAHostError(1002, @"画布文件不存在");
        }
        return nil;
    }

    Class packageClass = CamloPackageClass();
    Class controllerClass = CamloStateControllerClass();
    NSString *packageType = CamloPackageTypeConstant(
        isDirectory ? "kCAPackageTypeCAMLBundle" : "kCAPackageTypeCAMLFile");
    if (!packageClass || !controllerClass || !packageType) {
        if (outError) {
            *outError = CamloCAHostError(1005, @"这个系统版本不支持原生画布预览");
        }
        return nil;
    }

    @try {
        NSError *loadError = nil;
        CAPackage *pkg = [(id)packageClass packageWithContentsOfURL:url
                                                               type:packageType
                                                            options:nil
                                                              error:&loadError];
        if (!pkg || !pkg.rootLayer) {
            if (outError) {
                // 私有框架回的英文错误不往界面上漏，统一中文说法。
                *outError = CamloCAHostError(1003, @"画布加载失败，包可能和这个系统版本不合");
            }
            return nil;
        }

        CALayer *root = pkg.rootLayer;
        CAStateController *controller = [[(id)controllerClass alloc] initWithLayer:root];
        if ([controller respondsToSelector:@selector(setInitialStatesOfLayer:)]) {
            [controller setInitialStatesOfLayer:root];
        }

        _package = pkg;
        _rootLayer = root;
        _isGeometryFlipped = pkg.isGeometryFlipped;
        _documentSize = CamloReadDocumentSize(url, root);
        _primaryController = controller;
        return self;
    } @catch (NSException *exception) {
        if (outError) {
            *outError = CamloCAHostError(1004, @"画布加载失败，包可能已损坏");
        }
        return nil;
    }
}

- (nullable CAStateController *)controllerForTargetLayer:(CALayer *)targetLayer {
    if (!targetLayer) {
        return nil;
    }
    if (targetLayer == self.rootLayer) {
        return self.primaryController;
    }
    CAStateController *existing = [self.sublayerControllers objectForKey:targetLayer];
    if (existing) {
        return existing;
    }
    Class controllerClass = CamloStateControllerClass();
    if (!controllerClass) {
        return nil;
    }
    @try {
        CAStateController *created = [[(id)controllerClass alloc] initWithLayer:targetLayer];
        if ([created respondsToSelector:@selector(setInitialStatesOfLayer:)]) {
            [created setInitialStatesOfLayer:targetLayer];
        }
        [self.sublayerControllers setObject:created forKey:targetLayer];
        return created;
    } @catch (NSException *exception) {
        return nil;
    }
}

- (nullable CALayer *)resolveLayerWithStateNamed:(NSString *)stateName
                                        outState:(CAState * _Nullable * _Nullable)outState {
    if (!stateName.length || !self.rootLayer) {
        return nil;
    }

    @try {
        if ([self.rootLayer respondsToSelector:@selector(stateWithName:)]) {
            CAState *rootState = [self.rootLayer stateWithName:stateName];
            if (rootState) {
                if (outState) {
                    *outState = rootState;
                }
                return self.rootLayer;
            }

            for (CALayer *sublayer in self.rootLayer.sublayers) {
                if ([sublayer respondsToSelector:@selector(stateWithName:)]) {
                    CAState *subState = [sublayer stateWithName:stateName];
                    if (subState) {
                        if (outState) {
                            *outState = subState;
                        }
                        return sublayer;
                    }
                }
            }
        }
    } @catch (NSException *exception) {
        return nil;
    }

    return nil;
}

- (BOOL)hasStateNamed:(NSString *)stateName {
    return [self resolveLayerWithStateNamed:stateName outState:NULL] != nil;
}

- (void)applyInitialStates {
    if (self.primaryController && self.rootLayer &&
        [self.primaryController respondsToSelector:@selector(setInitialStatesOfLayer:)]) {
        @try {
            [self.primaryController setInitialStatesOfLayer:self.rootLayer];
        } @catch (NSException *exception) {
        }
    }
    for (CALayer *layer in self.sublayerControllers) {
        CAStateController *controller = [self.sublayerControllers objectForKey:layer];
        if (![controller respondsToSelector:@selector(setInitialStatesOfLayer:)]) {
            continue;
        }
        @try {
            [controller setInitialStatesOfLayer:layer];
        } @catch (NSException *exception) {
        }
    }
}

- (BOOL)transitionToStateNamed:(NSString *)stateName speed:(float)speed {
    CAState *state = nil;
    CALayer *targetLayer = [self resolveLayerWithStateNamed:stateName outState:&state];
    if (!targetLayer || !state) {
        return NO;
    }

    CAStateController *controller = [self controllerForTargetLayer:targetLayer];
    if (!controller) {
        return NO;
    }

    if (![controller respondsToSelector:@selector(setState:ofLayer:transitionSpeed:)]) {
        return NO;
    }
    @try {
        [controller setState:state ofLayer:targetLayer transitionSpeed:speed];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

- (void)teardown {
    // 逐个 @try：一个控制器拆坏了不能连累其余的清理。
    if ([self.primaryController respondsToSelector:@selector(cancelTimers)]) {
        @try {
            [self.primaryController cancelTimers];
        } @catch (NSException *exception) {
        }
    }
    self.primaryController = nil;
    for (CALayer *layer in self.sublayerControllers) {
        CAStateController *controller = [self.sublayerControllers objectForKey:layer];
        if (![controller respondsToSelector:@selector(cancelTimers)]) {
            continue;
        }
        @try {
            [controller cancelTimers];
        } @catch (NSException *exception) {
        }
    }
    [self.sublayerControllers removeAllObjects];
}

+ (BOOL)hostAvailable {
    return CamloPackageClass() != nil
        && CamloStateControllerClass() != nil
        && CamloPackageTypeConstant("kCAPackageTypeCAMLBundle") != nil
        && CamloPackageTypeConstant("kCAPackageTypeCAMLFile") != nil;
}

+ (nullable NSNumber *)safeNumberValueForKeyPath:(NSString *)keyPath
                                         onLayer:(CALayer *)layer {
    if (!layer || !CamloIsSafeKeyPath(keyPath)) {
        return nil;
    }
    @try {
        id value = [layer valueForKeyPath:keyPath];
        return [value isKindOfClass:[NSNumber class]] ? value : nil;
    } @catch (NSException *exception) {
        return nil;
    }
}

+ (BOOL)safeSetNumberValue:(double)value
                forKeyPath:(NSString *)keyPath
                   onLayer:(CALayer *)layer {
    if (!layer || !CamloIsSafeKeyPath(keyPath) || !isfinite(value)) {
        return NO;
    }
    @try {
        [layer setValue:@(value) forKeyPath:keyPath];
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}

- (void)dealloc {
    [self teardown];
}

@end
