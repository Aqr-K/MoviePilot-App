#import "MPPluginLynxView.h"
#import <Lynx/LynxEnv.h>
#import <Lynx/LynxError.h>
#import <Lynx/LynxView.h>

#import <Lynx/LynxTemplateResourceFetcher.h>
#import <Lynx/LynxModule.h>

@interface MPPluginActions : NSObject <LynxModule>
@property(nonatomic, copy) void (^dispatchAction)(NSString *, NSString *);
@end

@implementation MPPluginActions
+ (NSString *)name { return @"MoviePilotPlugin"; }
+ (NSDictionary *)methodLookup { return @{@"dispatch": NSStringFromSelector(@selector(dispatch:value:))}; }
- (instancetype)initWithParam:(id)param {
  if ((self = [super init])) { self.dispatchAction = param; }
  return self;
}
- (void)dispatch:(NSString *)name value:(NSString *)value {
  dispatch_async(dispatch_get_main_queue(), ^{ if (self.dispatchAction) self.dispatchAction(name, value); });
}
@end

@interface MPPageFetcher : NSObject <LynxTemplateResourceFetcher>
@property(nonatomic, copy) NSString *url;
@property(nonatomic, strong) NSData *page;
@end

@implementation MPPageFetcher
- (void)fetchTemplate:(LynxResourceRequest *)request onComplete:(LynxTemplateResourceCompletionBlock)callback {
  if ([request.url isEqualToString:self.url]) {
    callback([[LynxTemplateResource alloc] initWithNSData:self.page], nil);
  } else {
    callback(nil, [NSError errorWithDomain:@"MPPlugin" code:404 userInfo:nil]);
  }
}
- (void)fetchSSRData:(LynxResourceRequest *)request onComplete:(LynxSSRResourceCompletionBlock)callback {
  callback(nil, [NSError errorWithDomain:@"MPPlugin" code:404 userInfo:nil]);
}
@end

@interface MPPluginLynxView () <LynxViewLifecycle>
@end

@implementation MPPluginLynxView {
  LynxView *_view;
  NSData *_template;
  LynxTemplateData *_data;
  void (^_onFailure)(void);
}

- (instancetype)initWithTemplate:(NSData *)bundle initialJSON:(NSString *)initialJSON
                       onFailure:(void (^)(void))onFailure {
  return [self initWithHost:bundle page:nil url:nil initialJSON:initialJSON action:nil onFailure:onFailure];
}

- (instancetype)initWithHost:(NSData *)bundle page:(NSData *)page url:(NSString *)url
                 initialJSON:(NSString *)initialJSON action:(void (^)(NSString *, NSString *))action
                   onFailure:(void (^)(void))onFailure {
  if ((self = [super initWithFrame:CGRectZero])) {
    [LynxEnv sharedInstance];
    _view = [[LynxView alloc] initWithBuilderBlock:^(LynxViewBuilder *builder) {
      builder.config = [[LynxConfig alloc] initWithProvider:nil];
      if (page) {
        MPPageFetcher *fetcher = [MPPageFetcher new];
        fetcher.url = url;
        fetcher.page = page;
        builder.enableGenericResourceFetcher = LynxBooleanOptionTrue;
        builder.templateResourceFetcher = fetcher;
        [builder.config registerModule:MPPluginActions.class param:action];
      }
    }];
    _template = bundle;
    _data = [[LynxTemplateData alloc] initWithJson:initialJSON];
    _onFailure = [onFailure copy];
    [_view addLifecycleClient:self];
    [self addSubview:_view];
  }
  return self;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  _view.frame = self.bounds;
  if (_template && !CGRectIsEmpty(self.bounds)) {
    [_view loadTemplate:_template withURL:@"moviepilot://plugin/page" initData:_data];
    _template = nil;
    _data = nil;
  }
}

- (void)lynxView:(LynxView *)view didRecieveError:(NSError *)error {
  if ([error isKindOfClass:LynxError.class] && ((LynxError *)error).isFatal) {
    dispatch_async(dispatch_get_main_queue(), _onFailure);
  }
}

@end
