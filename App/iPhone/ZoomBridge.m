#import "ZoomBridge.h"

#if __has_include(<MobileRTC/MobileRTC.h>)
#import <MobileRTC/MobileRTC.h>

static BOOL sdkInitialized = NO;

@implementation ChawZoomAppDelegate
- (void)applicationDidBecomeActive:(UIApplication *)application {
    if (sdkInitialized) [[MobileRTC sharedRTC] appDidBecomeActive];
}
- (void)applicationWillResignActive:(UIApplication *)application {
    if (sdkInitialized) [[MobileRTC sharedRTC] appWillResignActive];
}
- (void)applicationDidEnterBackground:(UIApplication *)application {
    if (sdkInitialized) [[MobileRTC sharedRTC] appDidEnterBackground];
}
- (void)applicationWillTerminate:(UIApplication *)application {
    if (sdkInitialized) [[MobileRTC sharedRTC] appWillTerminate];
}
@end

@interface ChawZoomBridge () <MobileRTCAuthDelegate, MobileRTCCustomizedUIMeetingDelegate,
                            MobileRTCMeetingServiceDelegate, MobileRTCVideoSourceDelegate>
@property (nonatomic, strong) MobileRTCActiveVideoView *attendeeView;
@property (nonatomic, strong) MobileRTCMeetingJoinParam *joinParameters;
@property (nonatomic, strong) NSLock *videoLock;
@property (nonatomic, strong) MobileRTCVideoSender *sender;
@property (nonatomic) CGSize sendSize;
@property (nonatomic) double sendFrameRate;
@property (nonatomic) BOOL sending;
@property (nonatomic) BOOL joined;
@end

@implementation ChawZoomBridge

+ (BOOL)sdkAvailable { return YES; }

- (instancetype)init {
    self = [super init];
    if (self) {
        _videoLock = [NSLock new];
        _attendeeView = [[MobileRTCActiveVideoView alloc] initWithFrame:CGRectZero];
        _sendSize = CGSizeMake(960, 540);
        _sendFrameRate = 30;
    }
    return self;
}

- (UIView *)speakerView { return self.attendeeView; }

- (void)state:(ChawMeetingState)state message:(NSString *)message {
    if ([NSThread isMainThread]) {
        if (self.onState) self.onState(state, message);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ [self state:state message:message]; });
    }
}

- (void)joinNumber:(NSString *)number name:(NSString *)name password:(NSString *)password
               jwt:(NSString *)jwt zak:(NSString *)zak {
    MobileRTC *sdk = [MobileRTC sharedRTC];
    if (!sdkInitialized) {
        MobileRTCSDKInitContext *context = [MobileRTCSDKInitContext new];
        context.domain = @"zoom.us";
        context.enableCustomizeMeetingUI = YES;
        if (![sdk initialize:context]) {
            [self state:ChawMeetingStateFailed message:@"Zoom Meeting SDK could not initialize."];
            return;
        }
        sdkInitialized = YES;
    }

    MobileRTCAuthService *auth = [sdk getAuthService];
    if (!auth) {
        [self state:ChawMeetingStateFailed message:@"Zoom authentication is unavailable."];
        return;
    }

    MobileRTCMeetingJoinParam *params = [MobileRTCMeetingJoinParam new];
    params.meetingNumber = number;
    params.userName = name;
    params.password = password;
    params.zak = zak;
    params.noAudio = NO;
    params.noVideo = YES;
    self.joinParameters = params;
    [self state:ChawMeetingStateJoining message:@"Connecting to Zoom…"];
    auth.delegate = self;
    auth.jwtToken = jwt;
    [auth sdkAuth];
}

- (void)onMobileRTCAuthReturn:(MobileRTCAuthError)result {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.joinParameters) return;
        if (result != MobileRTCAuthError_Success) {
            self.joinParameters = nil;
            [self state:ChawMeetingStateFailed
               message:[NSString stringWithFormat:@"Zoom could not authorize the meeting (%ld).", (long)result]];
            return;
        }
        MobileRTC *sdk = [MobileRTC sharedRTC];
        MobileRTCMeetingService *service = [sdk getMeetingService];
        MobileRTCVideoSourceHelper *video = [sdk getVideoSourceHelper];
        if (!service || !video ||
            [video setExternalVideoSource:self videoDataFormat:MobileRTCFrameDataFormat_I420] != MobileRTCRawData_Success) {
            self.joinParameters = nil;
            [self state:ChawMeetingStateFailed message:@"Zoom would not accept the Chaw Camera video source."];
            return;
        }
        service.delegate = self;
        service.customizedUImeetingDelegate = self;
        MobileRTCMeetingSettings *settings = [sdk getMeetingSettings];
        [settings setMuteAudioWhenJoinMeeting:YES];
        [settings setMuteVideoWhenJoinMeeting:YES];
        MobileRTCMeetError err = [service joinMeetingWithJoinParam:self.joinParameters];
        self.joinParameters = nil;
        if (err != MobileRTCMeetError_Success) {
            [self state:ChawMeetingStateFailed
               message:[NSString stringWithFormat:@"Zoom could not join the meeting (%ld).", (long)err]];
        }
    });
}

- (void)onInitMeetingView {}
- (void)onDestroyMeetingView { [self finish]; }

- (void)onMeetingStateChange:(MobileRTCMeetingState)state {
    dispatch_async(dispatch_get_main_queue(), ^{
        switch (state) {
            case MobileRTCMeetingState_InMeeting: {
                if (!self.joined) {
                    self.joined = YES;
                    [self state:ChawMeetingStateJoined message:@"In Zoom meeting"];
                    [[MobileRTC sharedRTC] getMeetingService].delegate = self;
                    [self notifyMediaState];
                }
                [self refreshSpeaker];
                break;
            }
            case MobileRTCMeetingState_InWaitingRoom:
            case MobileRTCMeetingState_WaitingForHost:
                [self state:ChawMeetingStateWaiting message:@"Waiting for the host to admit you…"];
                break;
            case MobileRTCMeetingState_Idle:
            case MobileRTCMeetingState_Ended:
                if (!self.joinParameters) [self finish];
                break;
            case MobileRTCMeetingState_Failed:
                [self cleanUpMeeting];
                [self state:ChawMeetingStateFailed message:@"Zoom could not connect to the meeting."];
                break;
            default: break;
        }
    });
}

- (void)onMeetingError:(MobileRTCMeetError)error message:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (error != MobileRTCMeetError_Success) {
            [self cleanUpMeeting];
            NSString *detail = message.length ? message : [NSString stringWithFormat:@"Error %ld.", (long)error];
            [self state:ChawMeetingStateFailed message:detail];
        }
    });
}

- (void)notifyMediaState {
    MobileRTCMeetingService *service = [[MobileRTC sharedRTC] getMeetingService];
    BOOL videoOff = ![service isSendingMyVideo];
    if (self.onMediaState) self.onMediaState([service isMyAudioMuted], videoOff);
}

- (void)onMyVideoStateChange {
    dispatch_async(dispatch_get_main_queue(), ^{ [self notifyMediaState]; });
}

- (void)onSinkMeetingAudioStatusChange:(NSUInteger)userID {
    dispatch_async(dispatch_get_main_queue(), ^{ [self notifyMediaState]; });
}

- (void)onSinkMeetingActiveVideo:(NSUInteger)userID {
    dispatch_async(dispatch_get_main_queue(), ^{
        MobileRTCMeetingService *service = [[MobileRTC sharedRTC] getMeetingService];
        if (self.joined && userID != [service myselfUserID] && userID > 0) {
            BOOL available = [self.attendeeView showAttendeeVideoWithUserID:userID];
            if (self.onSpeakerAvailable) self.onSpeakerAvailable(available);
        } else {
            [self refreshSpeaker];
        }
    });
}

- (void)onSinkMeetingVideoStatusChange:(NSUInteger)userID {
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshSpeaker]; });
}

- (void)onSinkMeetingUserJoin:(NSUInteger)userID {
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshSpeaker]; });
}

- (void)onSinkMeetingUserLeft:(NSUInteger)userID {
    dispatch_async(dispatch_get_main_queue(), ^{ [self refreshSpeaker]; });
}

- (void)refreshSpeaker {
    if (!self.joined) return;
    MobileRTCMeetingService *service = [[MobileRTC sharedRTC] getMeetingService];
    NSUInteger localUser = [service myselfUserID];
    for (NSNumber *user in [service getInMeetingUserList]) {
        if (user.unsignedIntegerValue != localUser && [service isUserVideoSending:user.unsignedIntegerValue]) {
            BOOL available = [self.attendeeView showAttendeeVideoWithUserID:user.unsignedIntegerValue];
            if (self.onSpeakerAvailable) self.onSpeakerAvailable(available);
            return;
        }
    }
    [self.attendeeView stopAttendeeVideo];
    if (self.onSpeakerAvailable) self.onSpeakerAvailable(NO);
}

- (void)setMicrophoneMuted:(BOOL)muted {
    MobileRTCMeetingService *service = [[MobileRTC sharedRTC] getMeetingService];
    if (!muted) [service connectMyAudio:YES];
    [service muteMyAudio:muted];
    [self notifyMediaState];
}

- (void)setCameraMuted:(BOOL)muted {
    [[[MobileRTC sharedRTC] getMeetingService] muteMyVideo:muted];
    [self notifyMediaState];
}

- (void)leave {
    self.joinParameters = nil;
    [[[MobileRTC sharedRTC] getMeetingService] leaveMeetingWithCmd:LeaveMeetingCmd_Leave];
    [self finish];
}

- (void)finish {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self finish]; });
        return;
    }
    [self cleanUpMeeting];
    [self state:ChawMeetingStateIdle message:@"Left the Zoom meeting."];
}

- (void)cleanUpMeeting {
    self.joined = NO;
    self.joinParameters = nil;
    [self onUninitialized];
    [self.attendeeView stopAttendeeVideo];
    if (self.onSpeakerAvailable) self.onSpeakerAvailable(NO);
}

- (void)onInitialize:(MobileRTCVideoSender *)sender
 supportCapabilityArray:(NSArray<MobileRTCVideoCapabilityItem *> *)supported
 suggestCapabilityItem:(MobileRTCVideoCapabilityItem *)suggested {
    [self.videoLock lock];
    self.sender = sender;
    [self.videoLock unlock];
    [self onPropertyChange:supported suggestCapabilityItem:suggested];
}

- (void)onPropertyChange:(NSArray<MobileRTCVideoCapabilityItem *> *)supported
   suggestCapabilityItem:(MobileRTCVideoCapabilityItem *)suggested {
    if (suggested.width > 0 && suggested.height > 0) {
        [self.videoLock lock];
        self.sendSize = CGSizeMake(suggested.width & ~1, suggested.height & ~1);
        self.sendFrameRate = suggested.videoFrame > 0 ? MIN(30, suggested.videoFrame) : 30;
        [self.videoLock unlock];
    }
}

- (void)onStartSend {
    [self.videoLock lock];
    self.sending = YES;
    [self.videoLock unlock];
}
- (void)onStopSend {
    [self.videoLock lock];
    self.sending = NO;
    [self.videoLock unlock];
}
- (void)onUninitialized {
    [self.videoLock lock];
    self.sending = NO;
    self.sender = nil;
    [self.videoLock unlock];
}

- (CGSize)outboundSize {
    [self.videoLock lock];
    CGSize size = self.sending && self.sender ? self.sendSize : CGSizeZero;
    [self.videoLock unlock];
    return size;
}

- (double)outboundFrameRate {
    [self.videoLock lock];
    double rate = self.sendFrameRate;
    [self.videoLock unlock];
    return rate;
}

- (void)sendI420:(NSData *)data width:(NSInteger)width height:(NSInteger)height {
    [self.videoLock lock];
    MobileRTCVideoSender *sender = self.sending && self.sendSize.width == width && self.sendSize.height == height
        ? self.sender : nil;
    [self.videoLock unlock];
    if (sender && width > 0 && height > 0 && data.length == (NSUInteger)(width * height * 3 / 2)) {
        [sender sendVideoFrame:(char *)data.bytes width:width height:height dataLength:data.length rotation:0];
    }
}
@end

#else

@implementation ChawZoomAppDelegate
@end

@implementation ChawZoomBridge
+ (BOOL)sdkAvailable { return NO; }
- (UIView *)speakerView { return nil; }
- (void)joinNumber:(NSString *)number name:(NSString *)name password:(NSString *)password
               jwt:(NSString *)jwt zak:(NSString *)zak {
    if (self.onState) self.onState(ChawMeetingStateFailed, @"Link the Zoom Meeting SDK to join calls.");
}
- (CGSize)outboundSize { return CGSizeZero; }
- (double)outboundFrameRate { return 30; }
- (void)sendI420:(NSData *)data width:(NSInteger)width height:(NSInteger)height {}
- (void)setMicrophoneMuted:(BOOL)muted {}
- (void)setCameraMuted:(BOOL)muted {}
- (void)leave {}
@end

#endif
