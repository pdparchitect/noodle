// Copyright 2026 Petko D. Petkov (pdp)
// SPDX-License-Identifier: FSL-1.1-ALv2

#import <AVFAudio/AVFAudio.h>

NS_ASSUME_NONNULL_BEGIN

/// Owns the tap so failed startup and repeated stops cannot remove an unowned tap.
/// AVAudioEngine raises Objective-C exceptions for changing hardware formats;
/// these must be caught before they can unwind through a Swift concurrency task.
@interface NoodleAudioCapture : NSObject
- (instancetype)initWithEngine:(AVAudioEngine *)engine;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
- (BOOL)startWithBufferSize:(AVAudioFrameCount)bufferSize
                   handler:(AVAudioNodeTapBlock)handler
                     error:(NSError * _Nullable * _Nullable)error;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
