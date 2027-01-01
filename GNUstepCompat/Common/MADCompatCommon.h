//
//  MADCompatCommon.h
//  GNUstepCompat/Common
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The Objective-C shim imports and Apple type/macro spellings shared by the
//  Linux and Windows GNUstep preludes.  Each platform's MADCompat.h includes
//  this after its own C prelude and adds only its real platform differences.
//  Included by every headless Objective-C translation unit; never by Apple.
//

#ifndef MADCompatCommon_h
#define MADCompatCommon_h

#ifdef __OBJC__

#import "NSOperation+Name.h"
#import "NSFileManager+Ubiquity.h"
#import "NSFileCoordinator+Presenter.h"
#import "NSURL+SecurityScope.h"
#import "NSURL+FileSystem.h"
#import "NSKeyedUnarchiver+TopLevel.h"
#import "NSUndoManager+Handler.h"
#import "NSValue+Geometry.h"
#import "NSPropertyListSerialization+Stream.h"

#endif /* __OBJC__ */

// Apple's MacTypes.h carries the legacy scalar names the layout and driver
// classes use; GNUstep has no MacTypes.h.  The ones the frameworks reach for,
// and only off Apple, so Apple's own definitions are never shadowed.
typedef double Float64;
typedef signed char SInt8;
typedef short SInt16;
typedef int SInt32;
typedef long long SInt64;
typedef unsigned char UInt8;
typedef unsigned short UInt16;
typedef unsigned int UInt32;
typedef unsigned long long UInt64;
typedef unsigned char Boolean;

// Apple's Foundation defines this ARC attribute for methods returning a
// pointer into an object's insides; GNUstep's does not.  The declaration it
// marks here returns a void *, so the attribute's autorelease elision does
// not apply either way.
#ifndef NS_RETURNS_INNER_POINTER
#define NS_RETURNS_INNER_POINTER
#endif

// The double-underscore nullability spellings come from Apple's headers;
// GNUstep's do not carry them.  clang understands the single-underscore forms.
#ifndef __nullable
#define __nullable _Nullable
#endif
#ifndef __nonnull
#define __nonnull _Nonnull
#endif

#endif /* MADCompatCommon_h */
