/*-------------------------------------------------------------------------
*
* heap_checksum_helper.c
*
* DENTIFICATION
*	src/test/heap_checksum/heap_checksum_helper.c
*--------------------------------------------------------------------------
*/
#include "postgres.h"
#include "funcapi.h"
#include "nodes/pg_list.h"
#include "storage/buf_internals.h"
#include "storage/bufmgr.h"
#include "storage/smgr.h"
#include "access/xlog.h"
#include "access/xlogutils.h"

#ifdef PG_MODULE_MAGIC
PG_MODULE_MAGIC;
#endif

Datum invalidate_buffers(PG_FUNCTION_ARGS);

PG_FUNCTION_INFO_V1(invalidate_buffers);
Datum
invalidate_buffers(PG_FUNCTION_ARGS)
{
	RelFileLocator rlocator;
	SMgrRelation reln;
	ForkNumber	forknum = MAIN_FORKNUM;
	BlockNumber firstDelBlock = 0;

	rlocator.spcOid = PG_GETARG_OID(0);
	rlocator.dbOid = PG_GETARG_OID(1);
	rlocator.relNumber = (RelFileNumber) PG_GETARG_INT64(2);

	Assert(!InRecovery);		/* can't be used in recovery mode */

	/*
	 * Cloudberry: PG16 renamed DropRelFileNodeBuffers() to
	 * DropRelationBuffers() and RelFileNode to RelFileLocator.  Open the
	 * relation through smgropen() so the SMgrRelation is fully initialized
	 * (DropRelationBuffers() reads its cached fork sizes).  The test only
	 * corrupts heap and index files, so the md storage manager is right.
	 */
	reln = smgropen(rlocator, InvalidBackendId, SMGR_MD, NULL);
	DropRelationBuffers(reln, &forknum, 1, &firstDelBlock);

	PG_RETURN_BOOL(true);
}
