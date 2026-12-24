#import <XCTest/XCTest.h>

#import "BGSFlutterBreadcrumbFilter.h"

@import Bugsee.SPI;

/// What the breadcrumb filter protects: the SDK's decision runs exactly once for every crumb and is
/// never given the ORIGINAL crumb after a failure (fail closed), and nothing waits.

/// The SDK's crumb: setters that stick, or (frozen) do not.
@interface BGSFakeBreadcrumb : NSObject <BGSBreadcrumb>
@property(nonatomic, assign) NSTimeInterval timestamp;
@property(nonatomic, copy) NSString *category;
@property(nonatomic, assign) NSInteger level;
@property(nonatomic, copy) NSString *message;
@property(nonatomic, copy) NSString *type;
@property(nonatomic, copy, nullable) NSDictionary<NSString *, id> *data;
@property(nonatomic) BOOL frozen;
@end
@implementation BGSFakeBreadcrumb {
  NSString *_category;
  NSInteger _level;
  NSString *_message;
  NSString *_type;
  NSDictionary *_data;
}
- (instancetype)init {
  self = [super init];
  if (self) {
    _category = @"http";
    _level = BugseeLogLevelInfo;
    _message = @"GET https://x.test/?token=abc";
    _type = @"default";
  }
  return self;
}
- (NSString *)category { return _category; }
- (void)setCategory:(NSString *)value { if (!_frozen) _category = [value copy]; }
- (NSInteger)level { return _level; }
- (void)setLevel:(NSInteger)value { if (!_frozen) _level = value; }
- (NSString *)message { return _message; }
- (void)setMessage:(NSString *)value { if (!_frozen) _message = [value copy]; }
- (NSString *)type { return _type; }
- (void)setType:(NSString *)value { if (!_frozen) _type = [value copy]; }
- (NSDictionary *)data { return _data; }
- (void)setData:(NSDictionary *)value { if (!_frozen) _data = [value copy]; }
- (void)setDataValue:(id)value forKey:(NSString *)key {}
@end

@interface BGSBreadcrumbTask : NSObject
@property(nonatomic, copy) dispatch_block_t block;
@property(nonatomic) int64_t delayMs;
@property(nonatomic) BOOL cancelled;
@end
@implementation BGSBreadcrumbTask
@end

@interface BGSFlutterBreadcrumbFilterTests : XCTestCase
@end

@implementation BGSFlutterBreadcrumbFilterTests {
  BGSFlutterBreadcrumbFilter *_filter;
  id _owner;
  NSMutableArray<BGSBreadcrumbTask *> *_timers;
  NSMutableArray<dispatch_block_t> *_posted;
  NSMutableArray<BGSFlutterBreadcrumbRequest *> *_delivered;
  NSMutableArray<dispatch_block_t> *_unreachables;
  NSMutableArray *_installs;
  int64_t _now;
  BOOL _postRuns;
  BOOL _installThrows;
  BOOL _sinkThrows;
}

- (void)setUp {
  _timers = [NSMutableArray array];
  _posted = [NSMutableArray array];
  _delivered = [NSMutableArray array];
  _unreachables = [NSMutableArray array];
  _installs = [NSMutableArray array];
  _now = 0;
  _installThrows = NO;
  _sinkThrows = NO;
  __unsafe_unretained BGSFlutterBreadcrumbFilterTests *test = self;
  _filter = [[BGSFlutterBreadcrumbFilter alloc]
      initWithScheduler:^id(dispatch_block_t task, int64_t delayMs) {
        BGSBreadcrumbTask *t = [[BGSBreadcrumbTask alloc] init];
        t.block = task;
        t.delayMs = delayMs;
        [test->_timers addObject:t];
        return t;
      }
      cancel:^(id token) {
        ((BGSBreadcrumbTask *)token).cancelled = YES;
      }
      platformPost:^(dispatch_block_t task) {
        [test->_posted addObject:task];
      }
      clock:^int64_t {
        return test->_now;
      }
      installer:^(id block) {
        if (test->_installThrows) {
          @throw [NSException exceptionWithName:@"sdk" reason:@"not ready" userInfo:nil];
        }
        [test->_installs addObject:block ?: @"removed"];
      }];
  _owner = [_filter attachSink:^(BGSFlutterBreadcrumbRequest *request, dispatch_block_t unreachable) {
    if (test->_sinkThrows) {
      @throw [NSException exceptionWithName:@"channel" reason:@"gone" userInfo:nil];
    }
    [test->_delivered addObject:request];
    [test->_unreachables addObject:unreachable];
  }];
}

- (void)runPosted {
  NSArray<dispatch_block_t> *tasks = [_posted copy];
  [_posted removeAllObjects];
  for (dispatch_block_t task in tasks) {
    task();
  }
}

/// Asks about `crumb`; returns the decisions it got (each is the crumb or NSNull for nil).
- (NSMutableArray *)ask:(BGSFakeBreadcrumb *)crumb {
  NSMutableArray *decisions = [NSMutableArray array];
  [_filter askBreadcrumb:crumb
                decision:^(id value) {
                  [decisions addObject:value ?: [NSNull null]];
                }];
  return decisions;
}

- (BGSFlutterBreadcrumbValue *)value:(NSString *)message {
  return [[BGSFlutterBreadcrumbValue alloc] initWithCategory:@"http"
                                                       level:@"info"
                                                     message:message
                                                        type:@"default"
                                                        data:nil];
}

- (void)enable {
  NSError *error = nil;
  XCTAssertTrue([_filter setEnabled:YES forOwner:_owner error:&error], @"%@", error);
}

- (void)testNoFilterSetDropsAtOnce {
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
  XCTAssertEqual(_posted.count, 0u);
}

- (void)testEnablingInstallsTheSdkFilterOnceAndDisablingRemovesIt {
  [self enable];
  [self enable];
  XCTAssertEqual(_installs.count, 1u);
  XCTAssertTrue(_filter.installed);
  XCTAssertTrue([_filter setEnabled:NO forOwner:_owner error:nil]);
  XCTAssertEqual(_installs.count, 2u);
  XCTAssertEqualObjects(_installs[1], @"removed");
  XCTAssertFalse(_filter.installed);
}

- (void)testAnSdkThatThrowsLeavesNothingChanged {
  _installThrows = YES;
  NSError *error = nil;
  XCTAssertFalse([_filter setEnabled:YES forOwner:_owner error:&error]);
  XCTAssertNotNil(error);
  XCTAssertFalse(_filter.installed);
  _installThrows = NO;
  XCTAssertEqualObjects([self ask:[[BGSFakeBreadcrumb alloc] init]], @[ [NSNull null] ]);
}

- (void)testAnEditedAnswerIsWrittenOntoTheSameCrumbAndRunsOnce {
  [self enable];
  BGSFakeBreadcrumb *crumb = [[BGSFakeBreadcrumb alloc] init];
  NSMutableArray *decisions = [self ask:crumb];
  XCTAssertEqual(decisions.count, 0u, @"nothing waits");
  [self runPosted];
  XCTAssertEqual(_delivered.count, 1u);
  XCTAssertEqualObjects(_delivered[0].crumb.message, @"GET https://x.test/?token=abc");
  XCTAssertEqualObjects(_delivered[0].crumb.level, @"info");
  XCTAssertEqual(_timers[0].delayMs, BGSFlutterBreadcrumbFilterDeadlineMs);

  BGSFlutterBreadcrumbValue *answer =
      [[BGSFlutterBreadcrumbValue alloc] initWithCategory:@"http"
                                                    level:@"fatal"
                                                  message:@"GET https://x.test/"
                                                     type:@"default"
                                                     data:@{@"n" : @1}];
  XCTAssertTrue([_filter answerRequestId:_delivered[0].requestId crumb:answer]);
  XCTAssertEqual(decisions.count, 1u);
  XCTAssertTrue(decisions[0] == crumb);
  XCTAssertEqualObjects(crumb.message, @"GET https://x.test/");
  XCTAssertEqual(crumb.level, BugseeLogLevelError, @"iOS has no fatal");
  XCTAssertEqualObjects(crumb.data, @{@"n" : @1});
  XCTAssertTrue(_timers[0].cancelled);
  XCTAssertFalse([_filter answerRequestId:_delivered[0].requestId crumb:nil]);
  XCTAssertEqual(decisions.count, 1u);
}

- (void)testANullAnswerDrops {
  [self enable];
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  [self runPosted];
  XCTAssertTrue([_filter answerRequestId:_delivered[0].requestId crumb:nil]);
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
}

- (void)testTheDeadlineDropsAndALateAnswerIsRefused {
  [self enable];
  BGSFakeBreadcrumb *crumb = [[BGSFakeBreadcrumb alloc] init];
  NSMutableArray *decisions = [self ask:crumb];
  [self runPosted];
  _timers[0].block();
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
  XCTAssertFalse([_filter answerRequestId:_delivered[0].requestId crumb:[self value:@"late"]]);
  XCTAssertEqual(decisions.count, 1u);
  XCTAssertEqualObjects(crumb.message, @"GET https://x.test/?token=abc");
}

- (void)testAnAnswerPastTheDeadlineBeforeTheTimerRanDrops {
  [self enable];
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  [self runPosted];
  _now += BGSFlutterBreadcrumbFilterDeadlineMs;
  XCTAssertTrue([_filter answerRequestId:_delivered[0].requestId crumb:[self value:@"late"]]);
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
}

- (void)testAnUnreachableDartDropsOnce {
  [self enable];
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  [self runPosted];
  _unreachables[0]();
  _unreachables[0]();
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
}

- (void)testASinkThatThrowsDrops {
  [self enable];
  _sinkThrows = YES;
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  [self runPosted];
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
}

- (void)testAnInvalidOrUnstickyAnswerDropsNeverTheOriginal {
  [self enable];
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  [self runPosted];
  BGSFlutterBreadcrumbValue *loud = [[BGSFlutterBreadcrumbValue alloc] initWithCategory:@"http"
                                                                                  level:@"loud"
                                                                                message:@"m"
                                                                                   type:@"default"
                                                                                   data:nil];
  XCTAssertTrue([_filter answerRequestId:_delivered[0].requestId crumb:loud]);
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);

  BGSFakeBreadcrumb *frozen = [[BGSFakeBreadcrumb alloc] init];
  frozen.frozen = YES;
  decisions = [self ask:frozen];
  [self runPosted];
  XCTAssertTrue([_filter answerRequestId:_delivered[1].requestId crumb:[self value:@"redacted"]]);
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);

  BGSFakeBreadcrumb *plain = [[BGSFakeBreadcrumb alloc] init];
  decisions = [self ask:plain];
  [self runPosted];
  BGSFlutterBreadcrumbValue *bad = [[BGSFlutterBreadcrumbValue alloc] initWithCategory:@"http"
                                                                                 level:@"info"
                                                                               message:@"m"
                                                                                  type:@"default"
                                                                                  data:@{@"when" : [NSDate date]}];
  XCTAssertTrue([_filter answerRequestId:_delivered[2].requestId crumb:bad]);
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
}

- (void)testACrumbThatCannotBeDescribedDropsWithoutAsking {
  [self enable];
  BGSFakeBreadcrumb *noLevel = [[BGSFakeBreadcrumb alloc] init];
  noLevel.level = 99;
  XCTAssertEqualObjects([self ask:noLevel], @[ [NSNull null] ]);
  BGSFakeBreadcrumb *dated = [[BGSFakeBreadcrumb alloc] init];
  dated.data = @{@"when" : [NSDate date]};
  XCTAssertEqualObjects([self ask:dated], @[ [NSNull null] ]);
  XCTAssertEqual(_posted.count, 0u);
}

- (void)testDataIsCopiedToWhatTheCodecCarries {
  NSDictionary *copy = [BGSFlutterBreadcrumbFilter
      copyData:@{@"i" : @3, @"list" : @[ @"a", [NSNull null] ], @"nested" : @{@"ok" : @YES}}];
  XCTAssertEqualObjects(copy, (@{@"i" : @3, @"list" : @[ @"a", [NSNull null] ], @"nested" : @{@"ok" : @YES}}));
  XCTAssertNil([BGSFlutterBreadcrumbFilter copyData:@{@(1) : @1}]);
  NSMutableDictionary *deep = [NSMutableDictionary dictionary];
  NSMutableDictionary *at = deep;
  for (NSUInteger i = 0; i < BGSFlutterBreadcrumbFilterMaxDepth + 2; i++) {
    NSMutableDictionary *next = [NSMutableDictionary dictionary];
    at[@"k"] = next;
    at = next;
  }
  XCTAssertNil([BGSFlutterBreadcrumbFilter copyData:deep]);
}

- (void)testAFullQueueDropsTheNextCrumb {
  [self enable];
  for (NSUInteger i = 0; i < BGSFlutterBreadcrumbFilterMaxPending; i++) {
    [self ask:[[BGSFakeBreadcrumb alloc] init]];
  }
  XCTAssertEqualObjects([self ask:[[BGSFakeBreadcrumb alloc] init]], @[ [NSNull null] ]);
}

- (void)testDetachingDropsOpenQuestionsButKeepsTheSdkFilterInstalled {
  [self enable];
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  [self runPosted];
  [_filter detachOwner:_owner];
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
  XCTAssertTrue(_filter.installed, @"fail closed: still installed");
  XCTAssertEqualObjects([self ask:[[BGSFakeBreadcrumb alloc] init]], @[ [NSNull null] ]);
}

- (void)testDisablingDropsThatEnginesOpenQuestions {
  [self enable];
  NSMutableArray *decisions = [self ask:[[BGSFakeBreadcrumb alloc] init]];
  [self runPosted];
  XCTAssertTrue([_filter setEnabled:NO forOwner:_owner error:nil]);
  XCTAssertEqualObjects(decisions, @[ [NSNull null] ]);
}

- (void)testTheInstalledSdkBlockAsksTheFilter {
  [self enable];
  void (^block)(id, id) = _installs[0];
  BGSFakeBreadcrumb *crumb = [[BGSFakeBreadcrumb alloc] init];
  NSMutableArray *decisions = [NSMutableArray array];
  block(crumb, ^(id value) {
    [decisions addObject:value ?: [NSNull null]];
  });
  [self runPosted];
  XCTAssertEqual(_delivered.count, 1u);
}

- (void)testAVerboseCrumbWithoutAMessageReachesDartAndKeepsItsLevel {
  [self enable];
  BGSFakeBreadcrumb *crumb = [[BGSFakeBreadcrumb alloc] init];
  crumb.level = BugseeLogLevelVerbose;
  crumb.message = nil;
  NSMutableArray *decisions = [self ask:crumb];
  [self runPosted];
  XCTAssertEqual(_delivered.count, 1u);
  XCTAssertNil(_delivered[0].crumb.message);
  XCTAssertEqualObjects(_delivered[0].crumb.level, @"debug");
  BGSFlutterBreadcrumbValue *answer =
      [[BGSFlutterBreadcrumbValue alloc] initWithCategory:@"http"
                                                    level:@"debug"
                                                  message:nil
                                                     type:@"default"
                                                     data:@{@"url" : @"https://x.test/"}];
  XCTAssertTrue([_filter answerRequestId:_delivered[0].requestId crumb:answer]);
  XCTAssertEqual(decisions.count, 1u);
  XCTAssertTrue(decisions[0] == crumb);
  XCTAssertEqual(crumb.level, BugseeLogLevelVerbose);
  XCTAssertNil(crumb.message);
  XCTAssertEqualObjects(crumb.data, @{@"url" : @"https://x.test/"});
}

- (void)testLevelsHaveTheirNames {
  XCTAssertEqualObjects(BGSFlutterBreadcrumbLevelName(BugseeLogLevelVerbose), @"debug");
  XCTAssertEqualObjects(BGSFlutterBreadcrumbLevelName(BugseeLogLevelError), @"error");
  XCTAssertEqualObjects(BGSFlutterBreadcrumbLevelName(BugseeLogLevelDebug), @"debug");
  XCTAssertNil(BGSFlutterBreadcrumbLevelName(0));
}

@end
