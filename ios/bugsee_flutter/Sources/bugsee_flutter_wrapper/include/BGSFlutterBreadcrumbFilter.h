#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// How long Dart gets to answer one breadcrumb before it is dropped. Inside the iOS SDK's own 10 s
/// (`+[Bugsee setBreadcrumbFilter:]`: past that the SDK drops the crumb and ignores a later answer).
/// The same value is `DEADLINE_MS` in `BreadcrumbFilterPipeline.java`; Dart's own, shorter, is
/// `breadcrumbFilterDartDeadline`; `test/breadcrumb_filter_drift_test.dart` compares them.
FOUNDATION_EXPORT const int64_t BGSFlutterBreadcrumbFilterDeadlineMs;
/// Questions outstanding at once; one more is dropped (memory stays bounded).
FOUNDATION_EXPORT const NSUInteger BGSFlutterBreadcrumbFilterMaxPending;
/// Nesting of a crumb's data that is still copied; deeper (or cyclic) data drops the crumb.
FOUNDATION_EXPORT const NSUInteger BGSFlutterBreadcrumbFilterMaxDepth;

/// The wire name of an iOS `BugseeLogLevel` (error 1, warning 2, info 3, debug 4; verbose 5 is named `debug`), or nil.
FOUNDATION_EXPORT NSString *_Nullable BGSFlutterBreadcrumbLevelName(NSInteger level);

/// A crumb as it crosses to and from Dart.
@interface BGSFlutterBreadcrumbValue : NSObject
@property(nonatomic, copy, readonly) NSString *category;
@property(nonatomic, copy, readonly) NSString *level;
@property(nonatomic, copy, readonly, nullable) NSString *message;
@property(nonatomic, copy, readonly) NSString *type;
@property(nonatomic, copy, readonly, nullable) NSDictionary<NSString *, id> *data;
- (instancetype)initWithCategory:(NSString *)category
                           level:(NSString *)level
                         message:(nullable NSString *)message
                            type:(NSString *)type
                            data:(nullable NSDictionary<NSString *, id> *)data;
@end

/// What reaches Dart for one crumb.
@interface BGSFlutterBreadcrumbRequest : NSObject
@property(nonatomic, copy, readonly) NSString *requestId;
@property(nonatomic, strong, readonly) BGSFlutterBreadcrumbValue *crumb;
@end

/// Sends a request to one engine's Dart isolate. Runs on the platform (main) thread. `unreachable`
/// must run when Dart cannot be reached (an error reply).
typedef void (^BGSFlutterBreadcrumbSink)(BGSFlutterBreadcrumbRequest *request,
                                         dispatch_block_t unreachable);
/// Arms a deadline; returns a token for the cancel block.
typedef id _Nullable (^BGSFlutterBreadcrumbScheduler)(dispatch_block_t task, int64_t delayMs);
typedef void (^BGSFlutterBreadcrumbCancel)(id token);
/// Runs a block on the platform (main) thread, never inline.
typedef void (^BGSFlutterBreadcrumbPlatformPost)(dispatch_block_t task);
typedef int64_t (^BGSFlutterBreadcrumbClock)(void);
/// Installs the SDK's breadcrumb filter (`BugseeBreadcrumbFilterBlock` as `id`), or removes it (nil).
typedef void (^BGSFlutterBreadcrumbInstaller)(id _Nullable filterBlock);
/// The SDK's decision block (`BugseeBreadcrumbFilterDecisionBlock`) as `id`-taking block.
typedef void (^BGSFlutterBreadcrumbDecision)(id _Nullable crumb);

/// The app's breadcrumb filter, as a round trip into Dart (opt-in: `Bugsee.setBreadcrumbFilter`).
///
/// Installed with `+[Bugsee setBreadcrumbFilter:]` only while a Dart filter is set (the SDK's other
/// route, the app's `BugseeDelegate`, is never touched). The SDK gives the filter a decision block it
/// must call once within 10 s; later calls are ignored, and a crumb not answered is dropped by the SDK.
///
/// FAIL CLOSED: every failure answers nil, which drops the crumb: no engine attached or none with a
/// filter, a crumb that cannot be described to Dart (a level without a name, data the codec cannot
/// carry), a full queue, an error reply (Dart not listening), a Dart answer that is not a valid crumb
/// or does not stick when written back, the deadline, an engine detaching, an error in here. The
/// ORIGINAL crumb is never passed back after a failure: it holds exactly what the filter exists to
/// redact.
///
/// NEVER BLOCKS: the SDK may call the filter on any thread (main among them) and Dart's reply is
/// delivered by the main thread, so a wait could deadlock. `-askBreadcrumb:decision:` registers the
/// request, arms the deadline, posts to the main queue and RETURNS; the decision block runs later, from
/// Dart's answer, the deadline or a failure, whichever is first, exactly once.
///
/// Process-wide: once installed, the SDK's filter stays until a Dart `setBreadcrumbFilter(null)`
/// removes it (when no other engine has one): while an engine is gone or restarting, crumbs are dropped,
/// not recorded unfiltered.
@interface BGSFlutterBreadcrumbFilter : NSObject

+ (instancetype)shared;

- (instancetype)initWithScheduler:(BGSFlutterBreadcrumbScheduler)scheduler
                           cancel:(BGSFlutterBreadcrumbCancel)cancel
                     platformPost:(BGSFlutterBreadcrumbPlatformPost)platformPost
                            clock:(BGSFlutterBreadcrumbClock)clock
                        installer:(BGSFlutterBreadcrumbInstaller)installer NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Whether the SDK's filter is installed by us.
@property(nonatomic, readonly, getter=isInstalled) BOOL installed;

/// Attaches one engine's Dart end (no filter until `-setEnabled:forOwner:error:`). Returns the owner.
- (id)attachSink:(BGSFlutterBreadcrumbSink)sink;
/// The engine is gone: its open questions are answered (dropped). The SDK's filter stays installed.
- (void)detachOwner:(id)owner;
/// Whether the Dart isolate of `owner` has a filter. YES installs the SDK's filter if it is not;
/// NO drops this engine's open questions and removes the SDK's filter when no engine has one left.
/// Returns NO with `error` when the SDK threw, and then nothing changed.
- (BOOL)setEnabled:(BOOL)enabled forOwner:(id)owner error:(NSError *_Nullable *_Nullable)error;

/// The SDK's entry point (`id<BGSBreadcrumb>` as `id`, so this header needs no SDK import). Returns
/// promptly on every path, never blocks, never throws, and arranges for `decision` to run exactly once.
- (void)askBreadcrumb:(id)breadcrumb decision:(BGSFlutterBreadcrumbDecision)decision;

/// Dart's answer: `answer` is the crumb to record, or nil to drop it. Returns whether the question
/// was still open (a late answer is ignored).
- (BOOL)answerRequestId:(NSString *)requestId crumb:(nullable BGSFlutterBreadcrumbValue *)answer;

/// A copy of `source` holding only what the standard codec carries (NSString, NSNumber, NSNull,
/// NSArray, NSDictionary with string keys), or nil when anything else is in it or it nests deeper
/// than the limit. Exposed for the tests.
+ (nullable NSDictionary<NSString *, id> *)copyData:(NSDictionary *)source;

@end

NS_ASSUME_NONNULL_END
