#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs a block and returns the reason if it raised an Objective-C exception, or nil if all went well.
/// AVAudioEngine raises these when the audio hardware changes under it, and Swift can't catch them.
NSString *_Nullable AXRunGuarded(void (NS_NOESCAPE ^block)(void));

NS_ASSUME_NONNULL_END
