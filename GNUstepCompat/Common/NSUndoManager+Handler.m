//
//  NSUndoManager+Handler.m
//  GNUstepCompat/Common
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "NSUndoManager+Handler.h"

#if !__APPLE__

// The invocation GNUstep stores has three pieces:
//   target   -- the caller's target; GNUstep(-classic) does not retain it, as
//               on Apple, and -removeAllActionsWithTarget: compares it by
//               identity.  It must therefore stay the invocation target.
//   selector -- a method every NSObject answers (below).
//   object   -- the proxy, which GNUstep retains as the invocation's object
//               argument; it owns the copied handler block until the action is
//               performed or removed.
// Keeping the real target as the invocation target is what makes target-based
// removal work and avoids extending the target's lifetime: the proxy holds no
// strong reference to it, and the block receives it as a parameter.
@interface MADCompatUndoHandler : NSObject
@property (nonatomic, copy) void (^handler)(id);
- (void)invokeWithTarget:(id)target;
@end

@implementation MADCompatUndoHandler

- (void)invokeWithTarget:(id)target {
	void (^handler)(id) = self.handler;
	if (handler != nil) {
		handler(target);
	}
}

@end

// The dispatcher every undo invocation targets.  NSObject already is the
// target's class in ordinary use; this method only forwards the handler call
// with the target the invocation carried.
@interface NSObject (MADCompatUndoDispatch)
- (void)madcompat_invokeUndoHandler:(MADCompatUndoHandler *)handler;
@end

@implementation NSObject (MADCompatUndoDispatch)

- (void)madcompat_invokeUndoHandler:(MADCompatUndoHandler *)handler {
	[handler invokeWithTarget:self];
}

@end

@implementation NSUndoManager (MADCompatHandler)

- (void)registerUndoWithTarget:(id)target handler:(void (^)(id target))handler {
	MADCompatUndoHandler *proxy = [[MADCompatUndoHandler alloc] init];
	proxy.handler = handler;
	[self registerUndoWithTarget:target
						selector:@selector(madcompat_invokeUndoHandler:)
						  object:proxy];
}

@end

#endif /* !__APPLE__ */
