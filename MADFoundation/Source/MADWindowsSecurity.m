//
//  MADWindowsSecurity.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADWindowsSecurity.h"

#if defined(_WIN32)
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <sddl.h>
#import "MADCompatPath.h"

void MADWinSidBufferFree(MADWinSidBuffer *buffer) {
	if (buffer == NULL) return;
	free(buffer->buffer);
	buffer->buffer = NULL;
	buffer->sid = NULL;
}

static BOOL MADWinCopyTokenSid(TOKEN_INFORMATION_CLASS infoClass, MADWinSidBuffer *outSID) {
	memset(outSID, 0, sizeof(*outSID));
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return NO;
	DWORD needed = 0;
	GetTokenInformation(token, infoClass, NULL, 0, &needed);
	if (needed == 0) {
		CloseHandle(token);
		return NO;
	}
	BYTE *buffer = calloc(1, needed);
	if (buffer == NULL) {
		CloseHandle(token);
		return NO;
	}
	if (!GetTokenInformation(token, infoClass, buffer, needed, &needed)) {
		free(buffer);
		CloseHandle(token);
		return NO;
	}
	CloseHandle(token);
	outSID->buffer = buffer;
	if (infoClass == TokenUser) outSID->sid = ((TOKEN_USER *)buffer)->User.Sid;
	else if (infoClass == TokenOwner) outSID->sid = ((TOKEN_OWNER *)buffer)->Owner;
	else {
		free(buffer);
		memset(outSID, 0, sizeof(*outSID));
		return NO;
	}
	return outSID->sid != NULL;
}

BOOL MADWinTokenIsAdministratorsMember(PSID administrators) {
	if (administrators == NULL) return NO;
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return NO;
	DWORD needed = 0;
	GetTokenInformation(token, TokenGroups, NULL, 0, &needed);
	BOOL member = NO;
	if (needed > 0) {
		BYTE *buffer = calloc(1, needed);
		if (buffer != NULL) {
			if (GetTokenInformation(token, TokenGroups, buffer, needed, &needed)) {
				TOKEN_GROUPS *groups = (TOKEN_GROUPS *)buffer;
				for (DWORD i = 0; i < groups->GroupCount; i++) {
					if (EqualSid(groups->Groups[i].Sid, administrators)) {
						member = YES;
						break;
					}
				}
			}
			free(buffer);
		}
	}
	CloseHandle(token);
	return member;
}

BOOL MADWinIdentityInit(MADWinIdentity *identity) {
	memset(identity, 0, sizeof(*identity));
	identity->system = identity->systemStorage;
	identity->administrators = identity->adminStorage;
	identity->ownerRights = identity->ownerRightsStorage;
	if (!MADWinCopyTokenSid(TokenUser, &identity->user)) return NO;
	if (!MADWinCopyTokenSid(TokenOwner, &identity->defaultOwner)) {
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	DWORD size = (DWORD)sizeof(identity->systemStorage);
	if (!CreateWellKnownSid(WinLocalSystemSid, NULL, identity->system, &size)) {
		MADWinSidBufferFree(&identity->defaultOwner);
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	size = (DWORD)sizeof(identity->adminStorage);
	if (!CreateWellKnownSid(WinBuiltinAdministratorsSid, NULL, identity->administrators, &size)) {
		MADWinSidBufferFree(&identity->defaultOwner);
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	// OWNER RIGHTS (S-1-3-4): the placeholder Windows places in owner-only
	// DACLs to mean "the object's current owner", not any fixed principal.
	size = (DWORD)sizeof(identity->ownerRightsStorage);
	if (!CreateWellKnownSid(WinCreatorOwnerRightsSid, NULL, identity->ownerRights, &size)) {
		MADWinSidBufferFree(&identity->defaultOwner);
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	identity->userIsAdministratorMember = MADWinTokenIsAdministratorsMember(identity->administrators);
	return YES;
}

void MADWinIdentityFree(MADWinIdentity *identity) {
	if (identity == NULL) return;
	MADWinSidBufferFree(&identity->defaultOwner);
	MADWinSidBufferFree(&identity->user);
}

BOOL MADWinOwnerIsAcceptable(PSID owner, const MADWinIdentity *identity) {
	if (owner == NULL || identity == NULL) return NO;
	if (EqualSid(owner, identity->user.sid)) return YES;
	if (EqualSid(owner, identity->defaultOwner.sid) &&
		(EqualSid(identity->defaultOwner.sid, identity->user.sid) ||
		 EqualSid(identity->defaultOwner.sid, identity->administrators))) return YES;
	if (identity->userIsAdministratorMember && EqualSid(owner, identity->administrators)) return YES;
	return NO;
}

BOOL MADWinOwnerIsCurrentUser(PSID owner, const MADWinIdentity *identity) {
	return owner != NULL && identity != NULL && identity->user.sid != NULL &&
		EqualSid(owner, identity->user.sid);
}

BOOL MADWinSidIsAllowed(PSID sid, const MADWinIdentity *identity) {
	return sid != NULL && identity != NULL &&
		(EqualSid(sid, identity->user.sid) ||
		 EqualSid(sid, identity->system) ||
		 EqualSid(sid, identity->administrators));
}

BOOL MADWinSidIsAllowedForOwner(PSID sid,
								PSID verifiedOwner,
								const MADWinIdentity *identity,
								BOOL allowOwnerRights) {
	if (sid == NULL || identity == NULL) return NO;
	if (MADWinSidIsAllowed(sid, identity)) return YES;
	if (!allowOwnerRights || identity->ownerRights == NULL) return NO;
	// OWNER RIGHTS denotes the object's verified owner.  It is acceptable only
	// when the caller verified on the same object that the owner passes the
	// existing acceptable-owner policy (including Administrators for an
	// administrator-member token, as in Windows owner-private temp directories);
	// it is never equated with the caller or allow-listed unconditionally.
	return EqualSid(sid, identity->ownerRights) && MADWinOwnerIsAcceptable(verifiedOwner, identity);
}

wchar_t *MADWinWidePath(NSString *path) {
	if (path.length == 0) return NULL;
	wchar_t *wide = MADCompatPathCopyWideUTF8(path.UTF8String);
	if (wide == NULL) return NULL;
	for (wchar_t *p = wide; *p != L'\0'; p++) {
		if (*p == L'/') *p = L'\\';
	}
	return wide;
}

BOOL MADWinMakePrivateSecurityDescriptor(const MADWinIdentity *identity,
										 BOOL isDirectory,
										 PSECURITY_DESCRIPTOR *outDescriptor,
										 DWORD *outErrorCode) {
	if (outDescriptor != NULL) *outDescriptor = NULL;
	if (outErrorCode != NULL) *outErrorCode = 0;
	if (identity == NULL || identity->user.sid == NULL) return NO;
	LPWSTR userString = NULL;
	if (!ConvertSidToStringSidW(identity->user.sid, &userString)) {
		if (outErrorCode != NULL) *outErrorCode = GetLastError();
		return NO;
	}
	wchar_t sddl[1024];
	int count = isDirectory
		? swprintf(sddl, 1024, L"O:%lsG:%lsD:P(A;OICI;FA;;;%ls)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)",
			userString, userString, userString)
		: swprintf(sddl, 1024, L"O:%lsG:%lsD:P(A;;FA;;;%ls)(A;;FA;;;SY)(A;;FA;;;BA)",
			userString, userString, userString);
	LocalFree(userString);
	if (count < 0 || count >= 1024) return NO;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, NULL)) {
		if (outErrorCode != NULL) *outErrorCode = GetLastError();
		return NO;
	}
	if (outDescriptor != NULL) *outDescriptor = descriptor;
	else LocalFree(descriptor);
	return YES;
}

BOOL MADWinVisitDacl(PACL dacl, BOOL (^visitor)(ACE_HEADER *header, PSID sid, ACCESS_MASK mask)) {
	if (dacl == NULL || visitor == nil) return NO;
	for (WORD index = 0; index < dacl->AceCount; index++) {
		PVOID acePointer = NULL;
		if (!GetAce(dacl, index, &acePointer) || acePointer == NULL) return NO;
		PACE_HEADER header = (PACE_HEADER)acePointer;
		PSID sid = NULL;
		ACCESS_MASK mask = 0;
		if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
			ACCESS_ALLOWED_ACE *ace = (ACCESS_ALLOWED_ACE *)acePointer;
			sid = (PSID)&ace->SidStart;
			mask = ace->Mask;
		} else if (header->AceType == ACCESS_DENIED_ACE_TYPE) {
			ACCESS_DENIED_ACE *ace = (ACCESS_DENIED_ACE *)acePointer;
			sid = (PSID)&ace->SidStart;
			mask = ace->Mask;
		}
		if (!visitor(header, sid, mask)) return NO;
	}
	return YES;
}

#endif /* defined(_WIN32) */
