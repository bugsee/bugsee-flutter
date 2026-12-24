#import "BGSFlutterBreadcrumbFilter.h"

#import <os/lock.h>

#import "BGSFlutterFacadeOps.h"

@import Bugsee.SPI;

const int64_t BGSFlutterBreadcrumbFilterDeadlineMs = 9000;
const NSUInteger BGSFlutterBreadcrumbFilterMaxPending = 32;
const NSUInteger BGSFlutterBreadcrumbFilterMaxDepth = 16;

NSString *BGSFlutterBreadcrumbLevelName(NSInteger level) {
  // iOS `BugseeLogLevel`: error 1, warning 2, info 3, debug 4, verbose 5 (no fatal). Verbose has no
  // name of its own on the wire: Dart sees `debug`, and `apply` keeps 5 when Dart answers `debug`.
  switch (level) {
    case BugseeLogLevelError:
      return @"error";
    case BugseeLogLevelWarning:
      return @"warning";
    case BugseeLogLevelInfo:
      return @"info";
    case BugseeLogLevelDebug:
    case BugseeLogLevelVerbose:
      return @"debug";
    default:
      return nil;
  }
}

@implementation BGSFlutterBreadcrumbValue
- (instancetype)initWithCategory:(NSString *)category
                           level:(NSString *)level
                         message:(NSString *)message
                            type:(NSString *)type
                            data:(NSDictionary<NSString *, id> *)data {
  self = [super init];
  if (self) {
    _category = [category copy];
    _level = [level copy];
    _message = [message copy];
    _type = [type copy];
    _data = [data copy];
  }
  return self;
}
@end

@interface BGSFlutterBreadcrumbRequest ()
- (instancetype)initWithRequestId:(NSString *)requestId crumb:(BGSFlutterBreadcrumbValue *)crumb;
@end

@implementation BGSFlutterBreadcrumbRequest
- (instancetype)initWithRequestId:(NSString *)requestId crumb:(BGSFlutterBreadcrumbValue *)crumb {
  self = [super init];
  if (self) {
    _requestId = [requestId copy];
    _crumb = crumb;
  }
  return self;
}
@end

@interface BGSFlutterBreadcrumbRegistration : NSObject
@property(nonatomic, copy) BGSFlutterBreadcrumbSink sink;
@property(nonatomic) BOOL enabled;
@end
@implementation BGSFlutterBreadcrumbRegistration
@end

/// One question that reached Dart. Removed from the table by whoever answers it (under the
/// pipeline's lock), so the decision block runs exactly once.
@interface BGSFlutterBreadcrumbPending : NSObject
@property(nonatomic, copy) NSString *requestId;
@property(nonatomic, strong) id crumb;
@property(nonatomic, copy) BGSFlutterBreadcrumbDecision decision;
@property(nonatomic, strong) id owner;
@property(nonatomic) int64_t expiresAtMs;
@property(nonatomic, strong, nullable) id timer;
@end
@implementation BGSFlutterBreadcrumbPending
@end

@implementation BGSFlutterBreadcrumbFilter {
  BGSFlutterBreadcrumbScheduler _schedule;
  BGSFlutterBreadcrumbCancel _cancel;
  BGSFlutterBreadcrumbPlatformPost _platformPost;
  BGSFlutterBreadcrumbClock _clock;
  BGSFlutterBreadcrumbInstaller _installer;
  /// Guards everything below. Never held while calling out: not the SDK, Dart's sink, the scheduler.
  os_unfair_lock _lock;
  /// Serialises `setEnabled` (which calls the SDK), taken before `_lock`, never inside it.
  NSLock *_setLock;
  NSMutableArray<BGSFlutterBreadcrumbRegistration *> *_registrations;  // most recent first
  NSMutableDictionary<NSString *, BGSFlutterBreadcrumbPending *> *_pending;
  uint64_t _counter;
  BOOL _installed;
}

+ (instancetype)shared {
  static BGSFlutterBreadcrumbFilter *shared = nil;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    dispatch_queue_t queue =
        dispatch_queue_create("com.bugsee.flutter.breadcrumb-deadline", DISPATCH_QUEUE_SERIAL);
    __block BGSFlutterBreadcrumbFilter *instance = nil;
    instance = [[BGSFlutterBreadcrumbFilter alloc]
        initWithScheduler:^id(dispatch_block_t task, int64_t delayMs) {
          dispatch_block_t block = dispatch_block_create(0, task);
          dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayMs * (int64_t)NSEC_PER_MSEC), queue,
                         block);
          return block;
        }
        cancel:^(id token) {
          dispatch_block_cancel((dispatch_block_t)token);
        }
        platformPost:^(dispatch_block_t task) {
          // Never inline, even when the SDK called us on the main thread.
          dispatch_async(dispatch_get_main_queue(), task);
        }
        clock:^int64_t {
          return (int64_t)([[NSProcessInfo processInfo] systemUptime] * 1000.0);
        }
        installer:^(id filterBlock) {
          [Bugsee setBreadcrumbFilter:(BugseeBreadcrumbFilterBlock)filterBlock];
        }];
    shared = instance;
  });
  return shared;
}

- (instancetype)initWithScheduler:(BGSFlutterBreadcrumbScheduler)scheduler
                           cancel:(BGSFlutterBreadcrumbCancel)cancel
                     platformPost:(BGSFlutterBreadcrumbPlatformPost)platformPost
                            clock:(BGSFlutterBreadcrumbClock)clock
                        installer:(BGSFlutterBreadcrumbInstaller)installer {
  self = [super init];
  if (self) {
    _schedule = [scheduler copy];
    _cancel = [cancel copy];
    _platformPost = [platformPost copy];
    _clock = [clock copy];
    _installer = [installer copy];
    _lock = OS_UNFAIR_LOCK_INIT;
    _setLock = [[NSLock alloc] init];
    _registrations = [NSMutableArray array];
    _pending = [NSMutableDictionary dictionary];
  }
  return self;
}

- (BOOL)isInstalled {
  os_unfair_lock_lock(&_lock);
  const BOOL installed = _installed;
  os_unfair_lock_unlock(&_lock);
  return installed;
}

#pragma mark - Engines

- (id)attachSink:(BGSFlutterBreadcrumbSink)sink {
  BGSFlutterBreadcrumbRegistration *registration = [[BGSFlutterBreadcrumbRegistration alloc] init];
  registration.sink = sink;
  os_unfair_lock_lock(&_lock);
  [_registrations insertObject:registration atIndex:0];
  os_unfair_lock_unlock(&_lock);
  return registration;
}

- (void)detachOwner:(id)owner {
  os_unfair_lock_lock(&_lock);
  [_registrations removeObject:owner];
  os_unfair_lock_unlock(&_lock);
  [self dropOwnedBy:owner];
}

- (BOOL)setEnabled:(BOOL)enabled forOwner:(id)owner error:(NSError **)error {
  [_setLock lock];
  @try {
    os_unfair_lock_lock(&_lock);
    const BOOL known = [_registrations containsObject:owner];
    const BOOL installed = _installed;
    os_unfair_lock_unlock(&_lock);
    if (!known) {
      return YES;
    }
    if (enabled) {
      if (!installed) {
        if (![self callInstaller:YES error:error]) {
          return NO;
        }
        os_unfair_lock_lock(&_lock);
        _installed = YES;
        os_unfair_lock_unlock(&_lock);
      }
      os_unfair_lock_lock(&_lock);
      ((BGSFlutterBreadcrumbRegistration *)owner).enabled = YES;
      os_unfair_lock_unlock(&_lock);
      return YES;
    }
    os_unfair_lock_lock(&_lock);
    ((BGSFlutterBreadcrumbRegistration *)owner).enabled = NO;
    BOOL any = NO;
    for (BGSFlutterBreadcrumbRegistration *registration in _registrations) {
      any = any || registration.enabled;
    }
    os_unfair_lock_unlock(&_lock);
    [self dropOwnedBy:owner];
    if (installed && !any) {
      if (![self callInstaller:NO error:error]) {
        return NO;
      }
      os_unfair_lock_lock(&_lock);
      _installed = NO;
      os_unfair_lock_unlock(&_lock);
    }
    return YES;
  } @finally {
    [_setLock unlock];
  }
}

- (BOOL)callInstaller:(BOOL)install error:(NSError **)error {
  @try {
    if (install) {
      __weak BGSFlutterBreadcrumbFilter *weakSelf = self;
      _installer(^(id breadcrumb, id decision) {
        [weakSelf askBreadcrumb:breadcrumb decision:decision];
      });
    } else {
      _installer(nil);
    }
    return YES;
  } @catch (NSException *exception) {
    if (error != NULL) {
      *error = [NSError
          errorWithDomain:@"com.bugsee.flutter"
                     code:1
                 userInfo:@{
                   NSLocalizedDescriptionKey : [NSString
                       stringWithFormat:@"setBreadcrumbFilter: the SDK threw %@",
                                        NSStringFromClass(exception.class)]
                 }];
    }
    return NO;
  }
}

#pragma mark - The SDK's questions

static void RunDecision(BGSFlutterBreadcrumbDecision decision, id crumb) {
  @try {
    decision(crumb);
  } @catch (NSException *exception) {
    NSLog(@"[BugseeFlutter] breadcrumb filter decision threw: %@",
          NSStringFromClass(exception.class));
  }
}

- (void)askBreadcrumb:(id)breadcrumb decision:(BGSFlutterBreadcrumbDecision)decision {
  @try {
    [self askUnsafe:breadcrumb decision:decision];
  } @catch (NSException *exception) {
    // Never the original crumb: drop it.
    RunDecision(decision, nil);
  }
}

- (void)askUnsafe:(id)breadcrumb decision:(BGSFlutterBreadcrumbDecision)decision {
  BGSFlutterBreadcrumbRegistration *target = nil;
  os_unfair_lock_lock(&_lock);
  for (BGSFlutterBreadcrumbRegistration *registration in _registrations) {
    if (registration.enabled) {
      target = registration;
      break;
    }
  }
  const BOOL full = _pending.count >= BGSFlutterBreadcrumbFilterMaxPending;
  os_unfair_lock_unlock(&_lock);
  if (target == nil || full) {
    RunDecision(decision, nil);
    return;
  }
  BGSFlutterBreadcrumbValue *value = [self snapshot:(id<BGSBreadcrumb>)breadcrumb];
  if (value == nil) {
    RunDecision(decision, nil);
    return;
  }
  BGSFlutterBreadcrumbPending *item = [[BGSFlutterBreadcrumbPending alloc] init];
  item.crumb = breadcrumb;
  item.decision = decision;
  item.owner = target;
  item.expiresAtMs = _clock() + BGSFlutterBreadcrumbFilterDeadlineMs;
  os_unfair_lock_lock(&_lock);
  item.requestId = [NSString stringWithFormat:@"%llu", ++_counter];
  _pending[item.requestId] = item;
  os_unfair_lock_unlock(&_lock);

  NSString *requestId = item.requestId;
  __weak BGSFlutterBreadcrumbFilter *weakSelf = self;
  item.timer = _schedule(
      ^{
        [weakSelf failRequestId:requestId];
      },
      BGSFlutterBreadcrumbFilterDeadlineMs);
  BGSFlutterBreadcrumbRequest *request =
      [[BGSFlutterBreadcrumbRequest alloc] initWithRequestId:requestId crumb:value];
  BGSFlutterBreadcrumbSink sink = target.sink;
  _platformPost(^{
    @try {
      sink(request, ^{
        [weakSelf failRequestId:requestId];
      });
    } @catch (NSException *exception) {
      [weakSelf failRequestId:requestId];
    }
  });
}

- (nullable BGSFlutterBreadcrumbPending *)takePending:(NSString *)requestId {
  os_unfair_lock_lock(&_lock);
  BGSFlutterBreadcrumbPending *item = _pending[requestId];
  [_pending removeObjectForKey:requestId];
  os_unfair_lock_unlock(&_lock);
  if (item.timer != nil) {
    @try {
      _cancel(item.timer);
    } @catch (NSException *exception) {
    }
    item.timer = nil;
  }
  return item;
}

/// A failure or the deadline: drop the crumb, if nobody answered it yet.
- (void)failRequestId:(NSString *)requestId {
  BGSFlutterBreadcrumbPending *item = [self takePending:requestId];
  if (item != nil) {
    RunDecision(item.decision, nil);
  }
}

- (void)dropOwnedBy:(id)owner {
  NSMutableArray<NSString *> *ids = [NSMutableArray array];
  os_unfair_lock_lock(&_lock);
  for (BGSFlutterBreadcrumbPending *item in _pending.allValues) {
    if (item.owner == owner) {
      [ids addObject:item.requestId];
    }
  }
  os_unfair_lock_unlock(&_lock);
  for (NSString *requestId in ids) {
    [self failRequestId:requestId];
  }
}

- (BOOL)answerRequestId:(NSString *)requestId crumb:(BGSFlutterBreadcrumbValue *)answer {
  BGSFlutterBreadcrumbPending *item = [self takePending:requestId];
  if (item == nil) {
    return NO;
  }
  if (answer == nil || _clock() - item.expiresAtMs >= 0) {
    RunDecision(item.decision, nil);
    return YES;
  }
  BOOL stuck = NO;
  @try {
    stuck = [self apply:answer to:(id<BGSBreadcrumb>)item.crumb];
  } @catch (NSException *exception) {
    stuck = NO;
  }
  RunDecision(item.decision, stuck ? item.crumb : nil);
  return YES;
}

#pragma mark - The crumb, to and from the wire

- (nullable BGSFlutterBreadcrumbValue *)snapshot:(id<BGSBreadcrumb>)crumb {
  NSString *category = crumb.category;
  NSString *level = BGSFlutterBreadcrumbLevelName(crumb.level);
  // A crumb the SDK made may carry no message (nil): it reaches Dart as null.
  NSString *message = crumb.message;
  NSString *type = crumb.type;
  if (![category isKindOfClass:[NSString class]] || level == nil ||
      (message != nil && ![message isKindOfClass:[NSString class]]) ||
      ![type isKindOfClass:[NSString class]]) {
    return nil;
  }
  NSDictionary *raw = crumb.data;
  NSDictionary *data = nil;
  if (raw != nil) {
    data = [BGSFlutterBreadcrumbFilter copyData:raw];
    if (data == nil) {
      return nil;
    }
  }
  return [[BGSFlutterBreadcrumbValue alloc] initWithCategory:category
                                                       level:level
                                                     message:message
                                                        type:type
                                                        data:data];
}

+ (NSDictionary<NSString *, id> *)copyData:(NSDictionary *)source {
  return CopyDictionary(source, 0);
}

static NSDictionary<NSString *, id> *CopyDictionary(NSDictionary *source, NSUInteger depth) {
  if (depth >= BGSFlutterBreadcrumbFilterMaxDepth || ![source isKindOfClass:[NSDictionary class]]) {
    return nil;
  }
  NSMutableDictionary<NSString *, id> *copy = [NSMutableDictionary dictionaryWithCapacity:source.count];
  for (id key in source) {
    if (![key isKindOfClass:[NSString class]]) {
      return nil;
    }
    id value = CopyValue(source[key], depth + 1);
    if (value == nil) {
      return nil;
    }
    copy[key] = value;
  }
  return copy;
}

/// nil: not carried. NSNull stands for null.
static id CopyValue(id value, NSUInteger depth) {
  if (value == nil || value == [NSNull null]) {
    return [NSNull null];
  }
  if ([value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]]) {
    return value;
  }
  if ([value isKindOfClass:[NSDictionary class]]) {
    return CopyDictionary(value, depth);
  }
  if ([value isKindOfClass:[NSArray class]]) {
    if (depth >= BGSFlutterBreadcrumbFilterMaxDepth) {
      return nil;
    }
    NSMutableArray *copy = [NSMutableArray arrayWithCapacity:[value count]];
    for (id item in value) {
      id carried = CopyValue(item, depth + 1);
      if (carried == nil) {
        return nil;
      }
      [copy addObject:carried];
    }
    return copy;
  }
  return nil;
}

/// Writes Dart's answer onto the crumb the SDK lent and reads every field back. Returns whether all
/// of it stuck; anything less drops the crumb (a half-edited one would keep what was not redacted).
- (BOOL)apply:(BGSFlutterBreadcrumbValue *)answer to:(id<BGSBreadcrumb>)crumb {
  NSInteger level = [BGSFlutterFacadeOps breadcrumbLevelForName:answer.level];
  if (level < 0) {
    return NO;
  }
  NSDictionary *data = nil;
  if (answer.data != nil) {
    data = [BGSFlutterBreadcrumbFilter copyData:answer.data];
    if (data == nil) {
      return NO;
    }
  }
  // Dart sees `debug` for both debug and verbose: an answer that names the crumb's own level keeps it.
  const NSInteger sent = crumb.level;
  if ([BGSFlutterBreadcrumbLevelName(sent) isEqualToString:answer.level]) {
    level = sent;
  }
  crumb.category = answer.category;
  crumb.level = level;
  crumb.message = answer.message;
  crumb.type = answer.type;
  crumb.data = data;
  if (![crumb.category isEqualToString:answer.category] || crumb.level != level ||
      // The SDK may store a missing message as @"" (and read it back so): nil and @"" are the same answer.
      ![(crumb.message ?: @"") isEqualToString:(answer.message ?: @"")] || ![crumb.type isEqualToString:answer.type]) {
    return NO;
  }
  NSDictionary *stored = crumb.data;
  // A missing and an empty dictionary are the same answer (the SDK may normalise one to the other).
  return [(stored ?: @{}) isEqualToDictionary:(data ?: @{})];
}

@end
