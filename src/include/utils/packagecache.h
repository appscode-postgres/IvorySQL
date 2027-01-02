/*-------------------------------------------------------------------------
 * Copyright 2025 IvorySQL Global Development Team
 * 
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 * 
 *     http://www.apache.org/licenses/LICENSE-2.0
 * 
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * File:packagecache.h
 *
 * Abstract:
 *		Definitions for the PLISQL Package cache
 *
 *
 * Copyright (c) 2024-2026, IvorySQL Global Development Team
 *
 * IDENTIFICATION
 *	  src/include/utils/packagecache.h
 *
 *-------------------------------------------------------------------------
 */

#ifndef PACKAGE_CACHE_H
#define PACKAGE_CACHE_H
#include "c.h"
#include "storage/itemptr.h"
#include "utils/palloc.h"
#include "lib/stringinfo.h"

/*
 * package cache status, to check package cache is invalid
 * at fast, if package cache status hasn't bee update,
 * we don't compile package and body tid and xid
 * we only use three bits at current,
 * first bit set for package specifications
 * the second bit set for whether it has a body
 * the three bit set for its body is updated or not
 * the fourth bit says that an update could have been missed, and the package
 * has to be checked before its next use
 */
typedef char PackageCacheStatus;

#define PACKAGE_SPECIFICATION_UPDATE_FLAG 0x01
#define PACKGE_HAS_BODY_FLAG	0x02
#define PACKAGE_BODY_UPDATE_FLAG 0x04
#define PACKAGE_UNCHECKED_FLAG 0x08

#define PACKAGE_SPECIFICATION_IS_UPDATED(_status) \
	(_status & PACKAGE_SPECIFICATION_UPDATE_FLAG)
#define PACKAGE_BODY_IS_UPDATED(_status) \
	(_status & PACKAGE_BODY_UPDATE_FLAG)
#define PACKAGE_HAS_BODY(_status) (_status & PACKGE_HAS_BODY_FLAG)

#define PACKAGE_SET_SPECIFICATION_UPDATE_FLAG(_status) \
	(_status | PACKAGE_SPECIFICATION_UPDATE_FLAG)
#define PACKAGE_SET_BODY_FLAG(_status) (_status | PACKGE_HAS_BODY_FLAG)
#define PACKAGE_SET_BODY_UPDATE_FLAG(_status) (_status | PACKAGE_BODY_UPDATE_FLAG)

typedef Oid PackageCacheKey;

/*
 * if define PACKAGE_CHECK_INVALID_BY_TUPLE
 * we check package invalid like function which
 * check xmin and tid
 * we don't need use this, because we register a system catalog
 * invalid function to notify
 */

typedef struct PackageCacheItem
{
	PackageCacheKey pkey;
	MemoryContext	ctxt;			/* memory context for PackageCacheItem and its source */
	uint32			package_hash_value;	/* package'hash value in catcache of PKGOID */
	uint32			body_hash_value;	/* package body hash value int catcache of PKGBODYOID */
	bool			intable;			/* cachitem is inserted in package hash table or not */
	bool			kept;				/* replaced, but stays until the transaction ends */
	PackageCacheStatus	cachestatus;	/* pg_package or pg_package_body has bee updated */
	TransactionId	package_xmin;	/* xmin of the row in pg_package */
	Oid				body_oid;		/* OID of the body, if it has one */
	TransactionId	body_xmin;		/* and xmin of its row */
	int				nsynonyms;		/* number of synonyms and types used to
									 * compile it */
	struct SynonymUse *synonyms;
	void			*source;		/* see pl_package.h for PLiSQL_package struct */
} PackageCacheItem;

typedef struct PackageCacheEntry
{
	PackageCacheKey key;
	PackageCacheItem *item;
} PackageCacheEntry;

/*
 * some userfull functions to compile package
 */
typedef enum
{
	PACKAGE_PARSE_TYPE,
	PACKAGE_PARSE_ROWTYPE,		/* the same for cursor%ROWTYPE */
	PACKAGE_PARSE_VAR,
	PACKAGE_PARSE_FUNC,
	PACKAGE_PARSE_PROC,
	PACKAGE_PARSE_ENTRY
} package_parse_flags;

extern PackageCacheItem *PackageCacheLookup(PackageCacheKey *key);
extern bool PackageCacheIsValid(PackageCacheKey *key, bool check_body);
extern void ValidatroPackage(Oid objectid, bool is_body, bool check);
extern PackageCacheItem *PackageHandle(Oid objectid, bool is_body);
extern void FreePackageCache(PackageCacheKey *key);
extern PackageCacheItem *PackageCacheDelete(PackageCacheKey *key);
extern void PackageCacheInsert(PackageCacheKey *key, PackageCacheItem *item);
extern PGDLLIMPORT MemoryContext PackageCacheContext;
extern List *PackageCacheListItems(void);

extern void ResetPackageCaches(void);
extern bool ResetPackageContext(Oid pkg_oid);
extern void InvalidateDependentPackage(Oid classId, Oid objectId);
extern int ResetAllPackagesContext(void);


extern void plisql_internel_funcs_init(void);

extern Oid get_top_function_info(FuncExpr *fexpr, bool *is_package);
extern Node *make_default_argument(Oid argtype, List *nextnames);
extern bool is_default_argument(Node *arg);
extern List *remove_default_arguments(List *args);
extern FuncExpr *resolve_package_call(FuncExpr *expr);
extern void resolve_package_calls(Node *node);
extern bool forget_package_calls(Node *node);

/* Changes whenever the session removes a package from its cache */
extern PGDLLIMPORT uint64 package_cache_removals;
extern void set_pkgtype_from_funcexpr(FuncExpr *funcexpr);
#endif

