//
//  madtar.h
//  MAD
//
//  Created by Michael Thomason on 5/19/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef madtar_h
#define madtar_h

#include <stdint.h>
#include <stddef.h>

#import <libxml2/libxml/list.h>

#import "archive.h"

/// The modification time every member carries in a reproducible archive: 2001-01-12
/// 00:00:00 UTC, the instant MADCLIPinPDFMetadata pins a PDF's dates to.  A constant
/// rather than the file's own mtime, which is what makes two archives of the same
/// members equal (docs/project/registers/BUGS.md, the .mad byte-identity entry).
#define MADArchiveReproducibleModificationTime 979257600

int mad_copy_data(struct archive *, struct archive *);
int mad_extract(const char *, const char *, const char *);
/// Validates one archive member name without touching the filesystem; on refusal
/// a malloc'd reason is placed in \p out_reason when asked.
int mad_archive_validate_member_path(const char *, char **);
/// Extract the archive at \p source, starting at \p header_offset bytes, into
/// exactly \p root.  The root may exist as a directory (pre-existing entries are
/// never overwritten) or be created fresh.  No process working directory is
/// changed.  On failure a malloc'd reason is placed in \p out_reason when asked.
int mad_extract_root(const char *, const char *, long long, char **);
/// Compose the 16-byte header and the bzip2 body at \p body_path into a new file
/// at \p stage_path (exclusive), fsync it and atomically replace \p archive_path.
/// The previous archive is untouched on any failure.  Paths are UTF-8 on Windows
/// and filesystem representation elsewhere.  A failure reason may be returned.
int mad_write_archive_file(const char *, const char *, const uint8_t *, size_t,
						   const char *, char **);
void mad_archive_entry_set_attributes(struct archive_entry **, struct stat *, int reproducible);
int mad_archive_write_file(struct archive *, const char *, const char *, int reproducible);

#endif /* madtar_h */
