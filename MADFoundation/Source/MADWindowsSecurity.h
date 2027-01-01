//
//  MADWindowsSecurity.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Internal shared Windows identity and DACL inspection mechanics used by
//  MADPrivateStorage and the credential stores.  Only the mechanics are
//  shared: each caller states its own policy (which principals are trusted,
//  whether OWNER RIGHTS is acceptable, whether a grant is read access) so the
//  stricter credential policy and the result-storage policy stay explicit.
//  Compiled only on Windows; an empty translation unit elsewhere.
//

#ifndef MAD_MADWindowsSecurity_h
#define MAD_MADWindowsSecurity_h

#if defined(_WIN32)

#import <Foundation/Foundation.h>
#include <windows.h>
#include <aclapi.h>
#include <accctrl.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
	BYTE *buffer;
	PSID sid;
} MADWinSidBuffer;

typedef struct {
	MADWinSidBuffer user;
	MADWinSidBuffer defaultOwner;
	BYTE systemStorage[SECURITY_MAX_SID_SIZE];
	PSID system;
	BYTE adminStorage[SECURITY_MAX_SID_SIZE];
	PSID administrators;
	BYTE ownerRightsStorage[SECURITY_MAX_SID_SIZE];
	PSID ownerRights;
	BOOL userIsAdministratorMember;
} MADWinIdentity;

/// Releases the token SID buffers inside a SID buffer holder.
void MADWinSidBufferFree(MADWinSidBuffer *buffer);

/// Reads the current process token's user, its default owner, the SYSTEM and
/// Administrators well-known SIDs, and the OWNER RIGHTS (S-1-3-4) SID.
BOOL MADWinIdentityInit(MADWinIdentity *identity);
void MADWinIdentityFree(MADWinIdentity *identity);

/// YES when the process token is a member of the Administrators group.
BOOL MADWinTokenIsAdministratorsMember(PSID administrators);

/// YES when the object's verified owner is an acceptable owner for result
/// storage: the current user, the user's default owner, or Administrators when
/// the process token is an administrator member.  This does not inspect any
/// DACL.
BOOL MADWinOwnerIsAcceptable(PSID _Nullable owner, const MADWinIdentity *identity);

/// YES only when the verified owner is the current user (not merely an
/// acceptable administrator owner).  Used for workspace/reparse identity checks
/// and callers with a strict caller-identity requirement.
BOOL MADWinOwnerIsCurrentUser(PSID _Nullable owner, const MADWinIdentity *identity);

/// YES when the SID is one of the trusted principals: the current user,
/// SYSTEM or Administrators.  OWNER RIGHTS is deliberately not a trusted
/// principal here; use MADWinSidIsAllowedForOwner when the caller's policy
/// accepts it for a verified owner accepted by the caller's ownership policy.
BOOL MADWinSidIsAllowed(PSID _Nullable sid, const MADWinIdentity *identity);

/// YES when the SID is a trusted principal, or when it is the OWNER RIGHTS
/// (S-1-3-4) SID, the object's verified owner passes the caller's existing
/// acceptable-owner policy (current user, the user's default owner, or
/// Administrators for an administrator-member token), and the caller's policy
/// admits OWNER RIGHTS.  OWNER RIGHTS denotes the object's verified owner, not
/// an unconditionally allowed principal: a foreign owner or a policy that does
/// not admit OWNER RIGHTS still refuses it.
BOOL MADWinSidIsAllowedForOwner(PSID _Nullable sid,
								PSID _Nullable verifiedOwner,
								const MADWinIdentity *identity,
								BOOL allowOwnerRights);

/// Converts a UTF-8 path to a newly allocated wide string with '/' normalized
/// to '\'.  The caller frees the result.
wchar_t * _Nullable MADWinWidePath(NSString *path);

/// Copies the Windows LocalAppData Known Folder path to a newly malloc'd wide
/// string (free with free()), or NULL when the Known Folder is unavailable.
/// Uses the documented FOLDERID_LocalAppData GUID directly so the Shell COM
/// headers are not pulled into Objective-C translation units.
wchar_t * _Nullable MADWinCopyLocalAppDataPath(void);

/// Creates a new directory with the owner-private protected security
/// descriptor below.  Fails if the path already exists or cannot be created.
BOOL MADWinCreatePrivateDirectory(NSString *path, NSError * _Nullable * _Nullable error);

/// Replaces an existing directory's DACL with the protected owner-private DACL
/// (owner unchanged), for hardening recovery directories without stranding
/// their contents.  Refuses reparse points and non-directories.
BOOL MADWinHardenPrivateDirectory(NSString *path, NSError * _Nullable * _Nullable error);

/// Creates an owner-private security descriptor (owner/group = the current
/// user; protected DACL granting only the current user, SYSTEM and
/// Administrators) suitable for CreateDirectoryW/CreateFileW.  Returns NO and
/// sets *outErrorCode on failure.
BOOL MADWinMakePrivateSecurityDescriptor(const MADWinIdentity *identity,
										 BOOL isDirectory,
										 PSECURITY_DESCRIPTOR _Nullable * _Nullable outDescriptor,
										 DWORD * _Nullable outErrorCode);

/// Enumerates every ACE in a DACL.  The visitor receives the raw ACE header,
/// its SID for allow/deny ACEs (NULL for other ACE types) and its access mask.
/// Returning NO from the visitor stops the walk and makes the function return
/// NO, so callers fail closed on unknown or malformed entries.
BOOL MADWinVisitDacl(PACL dacl, BOOL (^visitor)(ACE_HEADER *header, PSID _Nullable sid, ACCESS_MASK mask));

NS_ASSUME_NONNULL_END

#endif /* defined(_WIN32) */

#endif /* MAD_MADWindowsSecurity_h */
