#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 封装 Lynx 原生视图与模板加载失败回调，供 SwiftUI 数据页使用。
@interface MPPluginLynxView : UIView
- (instancetype)initWithTemplate:(NSData *)bundle
                     initialJSON:(NSString *)initialJSON
                       onFailure:(void (^)(void))onFailure
    NS_SWIFT_NAME(init(template:initialJSON:onFailure:));
- (instancetype)initWithHost:(NSData *)host page:(NSData *)page url:(NSString *)url
                 initialJSON:(NSString *)initialJSON
                      action:(void (^)(NSString *, NSString *))action
                   onFailure:(void (^)(void))onFailure
    NS_SWIFT_NAME(init(host:page:url:initialJSON:action:onFailure:));
@end

NS_ASSUME_NONNULL_END
