#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs `block` and gives back the Objective-C exception it threw, or nil. Swift can't catch these; a WKWebView throws
/// one when a page that is suspended is reached into, and uncaught it ends the app.
NSException * _Nullable BLCatch(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
