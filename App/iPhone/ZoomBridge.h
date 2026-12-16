#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, ChawMeetingState) {
    ChawMeetingStateIdle, ChawMeetingStateJoining, ChawMeetingStateWaiting, ChawMeetingStateJoined,
    ChawMeetingStateFailed
};

@interface ChawZoomAppDelegate : UIResponder <UIApplicationDelegate>
@end

@interface ChawZoomBridge : NSObject
@property (class, nonatomic, readonly) BOOL sdkAvailable;
@property (nonatomic, readonly, nullable) UIView *speakerView;
@property (nonatomic, copy, nullable) void (^onState)(ChawMeetingState state, NSString *message);
@property (nonatomic, copy, nullable) void (^onMediaState)(BOOL audioMuted, BOOL videoMuted);
@property (nonatomic, copy, nullable) void (^onSpeakerAvailable)(BOOL available);
- (void)joinNumber:(NSString *)number name:(NSString *)name password:(NSString *)password
               jwt:(NSString *)jwt zak:(NSString *)zak;
- (CGSize)outboundSize;
- (double)outboundFrameRate;
- (void)sendI420:(NSData *)data width:(NSInteger)width height:(NSInteger)height;
- (void)setMicrophoneMuted:(BOOL)muted;
- (void)setCameraMuted:(BOOL)muted;
- (void)leave;
@end

NS_ASSUME_NONNULL_END
