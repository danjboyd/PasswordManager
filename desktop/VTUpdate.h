/* New versions of the app: looking for one, getting it, and starting the
 * program that puts it in place after we've quit. gnustep-packager's updater
 * does the work and checks the signatures. This holds what the card shows. */
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VTUpdateState) {
  VTUpdateNothing,    /* not looked yet */
  VTUpdateLooking,
  VTUpdateNewest,     /* this is the newest */
  VTUpdateFound,
  VTUpdateGetting,
  VTUpdateReady,      /* checked, and goes in with -putInPlace */
  VTUpdateDone,       /* this start is the first with the new version */
  VTUpdateFailed      /* `problem` says why */
};

@interface VTUpdate : NSObject
/* nil for a copy that something else updates, or nothing: a Debian package,
 * or one that was built without a key. */
- (nullable instancetype) init;
@property (nonatomic, readonly) VTUpdateState state;
@property (nonatomic, readonly, copy) NSString *version;
@property (nonatomic, readonly, copy, nullable) NSString *found, *problem;
@property (nonatomic, readonly, nullable) NSURL *notes;
/* Whether it looks by itself, once a day. Off until someone turns it on. */
@property (nonatomic) BOOL looksDaily;
/* There's something to say that nobody has read. */
@property (nonatomic) BOOL unread;
@property (nonatomic, copy, nullable) void (^changed)(void);
- (void) look;
- (void) get;
/* YES if it goes in once this process has ended. */
- (BOOL) putInPlace;
@end

NS_ASSUME_NONNULL_END
