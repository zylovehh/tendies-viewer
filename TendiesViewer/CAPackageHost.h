//
//  CAPackageHost.h
//  Camlo · 开幕
//
//  Exception-safe Objective-C host bridging QuartzCore CAPackage and
//  CAStateController for 120Hz hardware-accelerated CAML live preview.
//

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

@interface CamloCAStageController : NSObject

/// 私有类与常量是否都在（运行时动态查找，不链接私有符号）。
/// 不在时返回 NO，调用方走静态封面，不要硬加载。
+ (BOOL)hostAvailable;

/// 安全读图层数值属性：keyPath 先过白名单，再 @try 包住 KVC，
/// 非法路径返回 nil 而不是抛 NSUnknownKeyException 崩掉。
+ (nullable NSNumber *)safeNumberValueForKeyPath:(NSString *)keyPath
                                         onLayer:(CALayer *)layer;

/// 安全写图层数值属性：同上，写不进去返回 NO。
+ (BOOL)safeSetNumberValue:(double)value
                forKeyPath:(NSString *)keyPath
                   onLayer:(CALayer *)layer;

@property (nonatomic, strong, readonly) CALayer *rootLayer;
@property (nonatomic, assign, readonly) CGSize documentSize;
@property (nonatomic, assign, readonly) BOOL isGeometryFlipped;

- (nullable instancetype)initWithPackageURL:(NSURL *)url
                                      error:(NSError * _Nullable * _Nullable)outError;

- (BOOL)hasStateNamed:(NSString *)stateName;
- (void)applyInitialStates;
- (BOOL)transitionToStateNamed:(NSString *)stateName speed:(float)speed;
- (void)teardown;

@end

NS_ASSUME_NONNULL_END
