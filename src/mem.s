;
; mem.s - memory pools and growable buffers
;
; Alloc/Free use the application pool (exec v39 pools).  Every block
; remembers its size, so Free needs only the pointer.  Memory is cleared.
;
; With fast memory, Velox's memory comes from it: when there is none
; left, pages kept for Back give theirs up (KeepEvict), and only then is
; chip memory used, and only while CHIP_RESERVE of it stays free (the
; screen, the images' bitmaps and other programs need it).
;

	include	"velox.i"

	xdef	MemInit,MemExit,Alloc,Free,MemVec,MemRoom,PageNew,PageFree,PageAlloc,ArenaFree,ArenaBlock,ArenaBlockRaw
	xdef	BufReserve,BufAppend,BufAppendByte,BufAppendStr,BufClear,BufFree
	xref	FramesFree,EdForget
	xref	PageLeave,KeepEvict

	section	code,code

;--------------------------------------------------------------------
; MemInit - create the application pool
; Out: d0 = 0 on failure
;--------------------------------------------------------------------
MemInit:
	move.l	d2,-(sp)
	suba.l	a1,a1
	EXEC	FindTask
	move.l	d0,g_MainTask(a4)
	move.l	#MEMF_FAST|MEMF_TOTAL,d1	; fast memory?
	EXEC	AvailMem
	tst.l	d0
	beq.s	.nf
	moveq	#MEMF_FAST,d0
.nf:	move.l	d0,g_MemFast(a4)
	or.l	#MEMF_CLEAR,d0
	move.l	#16384,d1		; puddle size
	move.l	#4096,d2		; larger blocks get their own puddle
	EXEC	CreatePool
	move.l	d0,g_AppPool(a4)
	movem.l	(sp)+,d2
	tst.l	d0
	rts

;--------------------------------------------------------------------
; MemExit - free the page and all memory of the application pool
;--------------------------------------------------------------------
MemExit:
	bsr	PageFree
	move.l	g_AppPool(a4),d0
	beq.s	.x
	clr.l	g_AppPool(a4)
	move.l	d0,a0
	EXEC	DeletePool
.x:	rts

;--------------------------------------------------------------------
; Alloc - allocate cleared memory: from the pool, or else (no fast
; memory left, nothing kept to free) a block of its own (MemVec), its
; size marked with bit 31
; In:  d0 = size
; Out: d0 = pointer or 0 (g_Error = ERR_NOMEM)
;--------------------------------------------------------------------
Alloc:
	addq.l	#4,d0
	move.l	d0,-(sp)
.a:	move.l	(sp),d0
	move.l	g_AppPool(a4),a0
	EXEC	AllocPooled
	tst.l	d0
	bne.s	.ok
	bsr.s	MemEvict		; pages kept for Back give way
	bne.s	.a
	move.l	(sp),d0
	move.l	#MEMF_CLEAR,d1
	bsr.s	MemVec
	beq.s	.fail
	bset	#7,(sp)
.ok:	move.l	d0,a0
	move.l	(sp)+,(a0)+
	move.l	a0,d0
	rts
.fail:	addq.l	#4,sp
	SETERR	ERR_NOMEM
	moveq	#0,d0
	rts

;--------------------------------------------------------------------
; Free - free memory from Alloc
; In: a1 = pointer or 0
;--------------------------------------------------------------------
Free:
	move.l	a1,d0
	beq.s	.x
	move.l	-(a1),d0
	bmi.s	.vec
	move.l	g_AppPool(a4),a0
	EXEC	FreePooled
.x:	rts
.vec:	EXEC	FreeVec
	rts

;--------------------------------------------------------------------
; MemEvict - (Velox's task only: not the decoder or TLS process) free
; the page kept for Back farthest from the current entry
; Out: d0 = 1 if there was one (CCR set)
;--------------------------------------------------------------------
MemEvict:
	suba.l	a1,a1
	EXEC	FindTask
	cmp.l	g_MainTask(a4),d0
	bne.s	.no
	jmp	KeepEvict
.no:	moveq	#0,d0
	rts

;--------------------------------------------------------------------
; MemVec - AllocVec, fast memory first (see above; any task may call
; it, only Velox's frees kept pages for it)
; In:  d0 = size, d1 = MEMF_ANY or MEMF_CLEAR
; Out: d0 = memory or 0 (CCR set)
;--------------------------------------------------------------------
MemVec:
	movem.l	d2-d3,-(sp)
	move.l	d0,d2
	move.l	d1,d3
	tst.l	g_MemFast(a4)
	beq.s	.any			; (no fast memory: any)
.f:	move.l	d2,d0
	move.l	d3,d1
	or.l	#MEMF_FAST,d1
	EXEC	AllocVec
	tst.l	d0
	bne.s	.x
	bsr.s	MemEvict
	bne.s	.f
	moveq	#MEMF_CHIP,d1		; chip: if enough stays free (all
	EXEC	AvailMem		;  of it: one piece of it need not)
	move.l	d2,d1
	add.l	#CHIP_RESERVE+8,d1
	cmp.l	d1,d0
	blo.s	.no
.any:	move.l	d2,d0
	move.l	d3,d1
	EXEC	AllocVec
	tst.l	d0
.x:	movem.l	(sp)+,d2-d3
	rts
.no:	moveq	#0,d0
	bra.s	.x

;--------------------------------------------------------------------
; MemRoom - (Velox's task) is there a free block of d0 bytes of memory
; of type d1?  Pages kept for Back give theirs up for it.
; Out: d0 = 1 if so (CCR set)
;--------------------------------------------------------------------
MemRoom:
	movem.l	d2-d3,-(sp)
	move.l	d0,d2
	move.l	d1,d3
	or.l	#MEMF_LARGEST,d3
.l:	move.l	d3,d1
	EXEC	AvailMem
	cmp.l	d2,d0
	bhs.s	.y
	jsr	KeepEvict
	bne.s	.l
	moveq	#0,d0
	bra.s	.x
.y:	moveq	#1,d0
.x:	movem.l	(sp)+,d2-d3
	rts

;--------------------------------------------------------------------
; The page's memory: an arena of blocks (AllocVec, cleared), handed out
; in order and freed all at once.  g_PagePool is the block being used,
; the others follow it (ab_Next).  Being Velox's own blocks, a page can
; be written to disk and read back as they are (pagefile.s).
;--------------------------------------------------------------------
ARENA_CHUNK	equ	32768		; bytes of a block
ARENA_BIG	equ	8192		; larger: a block of its own

;--------------------------------------------------------------------
; PageNew - drop the current page's memory and start a new page
; Out: d0 = 0 on failure
;--------------------------------------------------------------------
PageNew:
	jsr	PageLeave		; (kept for Back, or freed)
	clr.l	g_PageDone(a4)		; (not in the history yet)
	clr.l	g_ImgCut(a4)
	clr.l	g_PageHash(a4)
	clr.l	g_PageStatus(a4)
	clr.l	g_PfFresh(a4)
	clr.l	g_FormTouched(a4)
	moveq	#-1,d0
	move.l	d0,g_PageHist(a4)
	move.l	#ARENA_CHUNK,d0
	bsr.s	ArenaBlock
	move.l	d0,g_PagePool(a4)
	bne.s	.x
	SETERR	ERR_NOMEM
	moveq	#0,d0			; (Z set again after SETERR)
.x:	rts

;--------------------------------------------------------------------
; ArenaBlock - a new arena block for d0 bytes
; Out: d0 = block or 0 (CCR set)
;--------------------------------------------------------------------
ArenaBlock:
	move.l	#MEMF_ANY|MEMF_CLEAR,d1
	bra.s	ArenaAlloc
; ArenaBlockRaw - the same, not cleared (it is read into at once)
ArenaBlockRaw:
	moveq	#MEMF_ANY,d1
ArenaAlloc:
	move.l	d0,-(sp)
	add.l	#AB_SIZEOF,d0
	bsr	MemVec			; (kept pages give way)
	move.l	(sp)+,d1
	tst.l	d0
	beq.s	.x
	move.l	d0,a0
	move.l	d1,ab_Size(a0)		; (ab_Next, ab_Used: 0)
	tst.l	d0
.x:	rts

;--------------------------------------------------------------------
; ArenaFree - free the arena blocks from a0 on
;--------------------------------------------------------------------
ArenaFree:
	move.l	a2,-(sp)
	move.l	a0,a2
.l:	move.l	a2,d0
	beq.s	.x
	move.l	d0,a1
	move.l	ab_Next(a2),a2
	EXEC	FreeVec
	bra.s	.l
.x:	move.l	(sp)+,a2
	rts

;--------------------------------------------------------------------
; PageFree - free the page's memory and source
;--------------------------------------------------------------------
PageFree:
	jsr	EdForget		; (undo steps of its fields: none)
	jsr	FramesFree		; (a page of frames: their views)
	clr.l	g_MapImg(a4)		; (maps.s)
	move.l	g_PageFreeHook(a4),d0	; (images free their bitmaps)
	beq.s	.nohook
	move.l	d0,a0
	jsr	(a0)
.nohook:
	lea	g_PageSrc(a4),a0
	bsr	BufFree
	clr.l	g_ViewLive(a4)		; (the runs point into the page)
	clr.l	g_Doc(a4)
	clr.l	g_Title(a4)
	clr.l	g_BaseHref(a4)
	move.l	g_PagePool(a4),a0
	clr.l	g_PagePool(a4)
	bra.s	ArenaFree

;--------------------------------------------------------------------
; PageAlloc - allocate cleared memory that lives as long as the page
; (4-byte aligned)
; In:  d0 = size
; Out: d0 = pointer or 0 (g_Error = ERR_NOMEM)
;--------------------------------------------------------------------
PageAlloc:
	addq.l	#3,d0
	moveq	#-4,d1
	and.l	d1,d0			; d0 = size
	move.l	g_PagePool(a4),d1	; in the block being used?
	beq.s	.fail			; (no page)
	move.l	d1,a1
	move.l	ab_Used(a1),d1
	add.l	d0,d1
	cmp.l	ab_Size(a1),d1
	bhi.s	.slow
	move.l	d1,ab_Used(a1)
	sub.l	d0,d1
	lea	AB_SIZEOF(a1,d1.l),a0
	move.l	a0,d0
	rts
.slow:	movem.l	d2/a2,-(sp)		; it does not fit
	move.l	d0,d2			; d2 = size
	move.l	a1,a2			; a2 = the block being used
	cmp.l	#ARENA_BIG,d2
	bhs.s	.big
	move.l	#ARENA_CHUNK,d0		; a new block, used from now on
	bsr	ArenaBlock		; (kept pages give way)
	beq.s	.nomem
	move.l	d0,a0
	move.l	a2,ab_Next(a0)
	move.l	a0,g_PagePool(a4)
	move.l	d2,d0
	movem.l	(sp)+,d2/a2
	bra.s	PageAlloc		; (it fits now)
.big:	move.l	d2,d0			; a block of its own, after it
	bsr	ArenaBlock
	beq.s	.nomem
	move.l	d0,a0
	move.l	d2,ab_Used(a0)
	move.l	ab_Next(a2),ab_Next(a0)
	move.l	a0,ab_Next(a2)
	lea	AB_SIZEOF(a0),a0
	move.l	a0,d0
	bra.s	.x
.nomem:	movem.l	(sp)+,d2/a2
.fail:	SETERR	ERR_NOMEM
	moveq	#0,d0			; (Z set again after SETERR)
	rts
.x:	movem.l	(sp)+,d2/a2
	rts

;--------------------------------------------------------------------
; BufReserve - make room for d0 more bytes (plus a terminating NUL)
; In:  a0 = Buf, d0 = extra bytes needed
; Out: d0 = 0 on failure; a0 preserved
;--------------------------------------------------------------------
BufReserve:
	movem.l	d2-d3/a2,-(sp)
	move.l	a0,a2
	move.l	buf_Len(a2),d2
	add.l	d0,d2
	addq.l	#1,d2			; d2 = bytes needed
	move.l	buf_Cap(a2),d3
	cmp.l	d3,d2
	bls.s	.ok
	tst.l	d3
	bne.s	.grow
	move.l	#256,d3
	bra.s	.check
.grow:	add.l	d3,d3
.check:	cmp.l	d3,d2
	bhi.s	.grow
	move.l	d3,d0
	bsr.s	Alloc
	beq.s	.fail
	move.l	buf_Data(a2),d1		; copy old contents
	beq.s	.new
	move.l	d0,-(sp)
	move.l	d1,a0
	move.l	d0,a1
	move.l	buf_Len(a2),d0
	EXEC	CopyMem
	move.l	buf_Data(a2),a1
	bsr.s	Free
	movem.l	(sp)+,d0
.new:	move.l	d0,buf_Data(a2)
	move.l	d3,buf_Cap(a2)
.ok:	moveq	#1,d0
.x:	move.l	a2,a0
	movem.l	(sp)+,d2-d3/a2
	rts
.fail:	moveq	#0,d0
	bra.s	.x

;--------------------------------------------------------------------
; BufAppend - append bytes
; In:  a0 = Buf, a1 = data, d0 = length
; Out: d0 = 0 on failure
;--------------------------------------------------------------------
BufAppend:
	movem.l	d2/a2-a3,-(sp)
	move.l	d0,d2
	move.l	a1,a3
	bsr.s	BufReserve
	beq.s	.x
	move.l	a0,a2
	move.l	a3,a0
	move.l	buf_Data(a2),a1
	add.l	buf_Len(a2),a1
	move.l	d2,d0
	EXEC	CopyMem
	add.l	d2,buf_Len(a2)
	move.l	buf_Data(a2),a0
	add.l	buf_Len(a2),a0
	clr.b	(a0)
	moveq	#1,d0
.x:	movem.l	(sp)+,d2/a2-a3
	rts

;--------------------------------------------------------------------
; BufAppendByte
; In:  a0 = Buf, d0.b = byte
; Out: d0 = 0 on failure
;--------------------------------------------------------------------
BufAppendByte:
	move.l	buf_Len(a0),d1		; room for it and the NUL?
	addq.l	#2,d1
	cmp.l	buf_Cap(a0),d1
	bhi.s	.grow
	move.l	buf_Data(a0),a1
	add.l	buf_Len(a0),a1
	move.b	d0,(a1)+
	clr.b	(a1)
	addq.l	#1,buf_Len(a0)
	moveq	#1,d0
	rts
.grow:	move.l	d0,-(sp)
	moveq	#1,d0
	bsr.s	BufReserve
	movem.l	(sp)+,d1
	beq.s	.x
	move.l	d1,d0
	bra.s	BufAppendByte		; (there is room now)
.x:	rts

;--------------------------------------------------------------------
; BufAppendStr - append a NUL terminated string
; In:  a0 = Buf, a1 = string
; Out: d0 = 0 on failure
;--------------------------------------------------------------------
BufAppendStr:
	move.l	a1,d1
.len:	tst.b	(a1)+
	bne.s	.len
	move.l	a1,d0
	sub.l	d1,d0
	subq.l	#1,d0
	move.l	d1,a1
	bra	BufAppend

;--------------------------------------------------------------------
; BufClear - set length to 0, keep the memory
; In: a0 = Buf
;--------------------------------------------------------------------
BufClear:
	clr.l	buf_Len(a0)
	move.l	buf_Data(a0),d0
	beq.s	.x
	move.l	d0,a1
	clr.b	(a1)
.x:	rts

;--------------------------------------------------------------------
; BufFree - release the memory of a Buf
; In: a0 = Buf
;--------------------------------------------------------------------
BufFree:
	move.l	buf_Data(a0),a1
	clr.l	buf_Data(a0)
	clr.l	buf_Len(a0)
	clr.l	buf_Cap(a0)
	bra	Free
