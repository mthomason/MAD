//
//  MADWindowsSecurity.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADWindowsSecurity.h"

#if defined(_WIN32)
#include <errno.h>
#include <stdlib.h>
#include <stdint.h>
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

wchar_t *MADWinCopyLocalAppDataPath(void) {
	// SHGetKnownFolderPath(FOLDERID_LocalAppData): {F1B32785-6FBA-4FCF-9D55-7B8E7F157091}.
	// Declared locally to avoid pulling shobjidl/exdisp COM interfaces into an
	// Objective-C translation unit; the ABI takes a pointer to the 16-byte GUID.
	static const struct { uint32_t data1; uint16_t data2; uint16_t data3; uint8_t data4[8]; } localAppData = {
		0xF1B32785u, 0x6FBAu, 0x4FCFu, { 0x9D, 0x55, 0x7B, 0x8E, 0x7F, 0x15, 0x70, 0x91 }
	};
	typedef HRESULT (WINAPI *MADSHGetKnownFolderPathFunction)(const void *, DWORD, HANDLE, PWSTR *);
	typedef void (WINAPI *MADCoTaskMemFreeFunction)(void *);
	HMODULE shell = GetModuleHandleW(L"shell32.dll");
	if (shell == NULL) return NULL;
	MADSHGetKnownFolderPathFunction getPath = (MADSHGetKnownFolderPathFunction)
		GetProcAddress(shell, "SHGetKnownFolderPath");
	HMODULE ole = GetModuleHandleW(L"ole32.dll");
	MADCoTaskMemFreeFunction freeTask = ole != NULL ? (MADCoTaskMemFreeFunction)
		GetProcAddress(ole, "CoTaskMemFree") : NULL;
	if (getPath == NULL || freeTask == NULL) return NULL;
	PWSTR widePath = NULL;
	if (FAILED(getPath(&localAppData, 0, NULL, &widePath)) || widePath == NULL) return NULL;
	size_t length = wcslen(widePath);
	wchar_t *copy = malloc((length + 1) * sizeof(wchar_t));
	if (copy != NULL) memcpy(copy, widePath, (length + 1) * sizeof(wchar_t));
	freeTask(widePath);
	return copy;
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

static NSError *MADWinSecurityError(NSString *message, DWORD code) {
	NSString *detail = message ?: @"The Windows security operation failed.";
	if (code != 0) detail = [NSString stringWithFormat:@"%@ (Windows error %lu).", detail, (unsigned long)code];
	return [NSError errorWithDomain: NSPOSIXErrorDomain
							   code: (NSInteger)(code == ERROR_ALREADY_EXISTS ? EEXIST : code)
						   userInfo: @{ NSLocalizedDescriptionKey: detail }];
}

BOOL MADWinCreatePrivateDirectory(NSString *path, NSError **error) {
	if (path.length == 0) {
		if (error) *error = MADWinSecurityError(@"The private directory path is empty.", 0);
		return NO;
	}
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADWinSecurityError(@"The current Windows user identity could not be read.", 0);
		return NO;
	}
	PSECURITY_DESCRIPTOR descriptor = NULL;
	DWORD descriptorError = 0;
	if (!MADWinMakePrivateSecurityDescriptor(&identity, YES, &descriptor, &descriptorError)) {
		MADWinIdentityFree(&identity);
		if (error) *error = MADWinSecurityError(@"The private directory access control could not be prepared.", descriptorError);
		return NO;
	}
	SECURITY_ATTRIBUTES attributes;
	attributes.nLength = sizeof(SECURITY_ATTRIBUTES);
	attributes.lpSecurityDescriptor = descriptor;
	attributes.bInheritHandle = FALSE;
	wchar_t *wide = MADWinWidePath(path);
	BOOL created = wide != NULL && CreateDirectoryW(wide, &attributes) != 0;
	DWORD createError = created ? 0 : GetLastError();
	if (created) {
		DWORD dirAttributes = GetFileAttributesW(wide);
		if (dirAttributes == INVALID_FILE_ATTRIBUTES ||
			(dirAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0 ||
			(dirAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
			RemoveDirectoryW(wide);
			created = NO;
			createError = ERROR_IO_DEVICE;
		}
	}
	free(wide);
	LocalFree(descriptor);
	MADWinIdentityFree(&identity);
	if (!created) {
		if (error) *error = MADWinSecurityError(@"The private directory could not be created.", createError);
		return NO;
	}
	return YES;
}

BOOL MADWinHardenPrivateDirectory(NSString *path, NSError **error) {
	if (path.length == 0) {
		if (error) *error = MADWinSecurityError(@"The private directory path is empty.", 0);
		return NO;
	}
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADWinSecurityError(@"The current Windows user identity could not be read.", 0);
		return NO;
	}
	PSECURITY_DESCRIPTOR descriptor = NULL;
	DWORD descriptorError = 0;
	if (!MADWinMakePrivateSecurityDescriptor(&identity, YES, &descriptor, &descriptorError)) {
		MADWinIdentityFree(&identity);
		if (error) *error = MADWinSecurityError(@"The private directory access control could not be prepared.", descriptorError);
		return NO;
	}
	BOOL present = NO, defaulted = NO;
	PACL dacl = NULL;
	if (!GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted) || !present || dacl == NULL) {
		LocalFree(descriptor);
		MADWinIdentityFree(&identity);
		if (error) *error = MADWinSecurityError(@"The private directory access control is unavailable.", ERROR_INVALID_ACL);
		return NO;
	}
	wchar_t *wide = MADWinWidePath(path);
	HANDLE handle = wide != NULL ? CreateFileW(wide, READ_CONTROL | WRITE_DAC | FILE_READ_ATTRIBUTES,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL) : INVALID_HANDLE_VALUE;
	free(wide);
	BOOL ok = NO;
	DWORD code = 0;
	if (handle != INVALID_HANDLE_VALUE) {
		BY_HANDLE_FILE_INFORMATION information;
		memset(&information, 0, sizeof(information));
		if (GetFileInformationByHandle(handle, &information) &&
			(information.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 &&
			(information.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) {
			code = SetSecurityInfo(handle, SE_FILE_OBJECT,
				DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
				NULL, NULL, dacl, NULL);
			ok = (code == ERROR_SUCCESS);
		} else {
			code = ERROR_DIRECTORY;
		}
		CloseHandle(handle);
	} else {
		code = GetLastError();
	}
	LocalFree(descriptor);
	MADWinIdentityFree(&identity);
	if (!ok && error) *error = MADWinSecurityError(@"The private directory access control could not be hardened.", code ? code : ERROR_ACCESS_DENIED);
	return ok;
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
