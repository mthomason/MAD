//
//  MADCompat.h
//  GNUstepCompat/Linux
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The Linux build's Objective-C prelude (see Linux/CMakeLists.txt, which
//  force-includes this one header -- a single -include, because CMake
//  de-duplicates repeated ones).
//
//  GNUstepCompat/Common/MADCompatCommon.h carries the compatibility shims and
//  Apple scalar spellings both headless platforms share.  This Linux overlay
//  adds only the Linux differences: the NSData options/error reader the
//  pinned gnustep-base 1.31.1 release lacks, and the glibc/BSD byte-order
//  helpers.  The Foundation and dispatch imports are gone: the frameworks'
//  headers and sources import what they use (see Linux/AGENTS.md for the
//  check that keeps them that way).
//

#ifndef MADCompat_h
#define MADCompat_h

#include "MADCompatCommon.h"

#ifdef __OBJC__
#import "NSData+ReadingOptions.h"
#endif /* __OBJC__ */

// 64-bit byte-order conversion is a BSD extension Apple's headers carry and
// glibc spells differently.  Only the two the frameworks call.
#if !__APPLE__
#include <endian.h>
#ifndef htonll
#define htonll(x) htobe64(x)
#endif
#ifndef ntohll
#define ntohll(x) be64toh(x)
#endif
#endif

#endif /* MADCompat_h */
