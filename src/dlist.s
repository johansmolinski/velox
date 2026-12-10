;
; dlist.s - the downloads' records and the Downloads tab
;
; Every download has a record (g_DlRecs, newest first): its address,
; its file, how far it came, whether it ended, stopped or failed.  They
; are kept in ENVARC:Velox/Downloads (a line each) and read when Velox
; starts; one that was downloading then is stopped there.  The last
; DR_KEEPDONE finished ones are kept, the others until removed.
;
; The Downloads tab (one, named DlTabName) shows about:downloads, made
; here (DlPage) from the records: a running one has a <progress dl=N>
; that gui.s fills from its record twice a second (DlBar), without a
; layout.  Its links are about:dl?VERB=N (DlAction: Stop, Restart,
; Remove, Clear finished, Resume).  A change (g_DlDirty) saves the records and
; makes the page anew; a download that begins opens the tab behind
; (g_DlNew): DlTabWork, from the event loop (dl.s DlWork).
;

	include	"velox.i"

	xdef	DlRecNew,DlRecsLoad,DlRecsSave,DlPage,DlAction,DlBar
	xdef	DlFreeName,DlTabShow,DlTabWork,DlTabUrl,DlRecFind
	xref	Alloc,Free,StrCopy,StrCopyN,StrLen,StrIPrefix,ParseDec,FmtUDec
	xref	Gen,GenEsc,ErrorText,TabByName,TabNew,TabShow,TabSelect
	xref	NavReload,TaskBusy,DlStopRec,DlRestart,DlResume,DlMove,LogEvent
	xref	AskPathIn

	section	code,code

DLLINE_MAX	equ	DR_SIZEOF+URL_MAX+64	; a line of the file

;--------------------------------------------------------------------
; DlRecNew - a new download's record (running), first in the list
; In:  a0 = its URL, a1 = its file
; Out: d0 = the record or 0 (no memory) (CCR set)
;--------------------------------------------------------------------
DlRecNew:
	movem.l	a2-a3,-(sp)
	move.l	a0,a2
	move.l	a1,a3
	jsr	StrLen
	add.l	#DR_SIZEOF+1,d0
	jsr	Alloc			; (cleared)
	beq.s	.x
	move.l	d0,-(sp)
	move.l	d0,a1
	move.l	g_DlRecs(a4),dr_Next(a1)
	move.l	a1,g_DlRecs(a4)
	addq.l	#1,g_DlIdNext(a4)
	move.l	g_DlIdNext(a4),dr_Id(a1)
	moveq	#DRS_RUN,d0
	move.l	d0,dr_State(a1)
	moveq	#-1,d0
	move.l	d0,dr_Length(a1)
	move.l	a3,a0
	lea	dr_Path(a1),a1
	move.l	#255,d0
	jsr	StrCopyN
	move.l	(sp),a1
	move.l	a2,a0
	lea	dr_Url(a1),a1
	jsr	StrCopy
	moveq	#1,d0
	move.l	d0,g_DlDirty(a4)
	move.l	d0,g_DlNew(a4)
	bsr.s	DlTrim
	move.l	(sp)+,d0
.x:	movem.l	(sp)+,a2-a3
	rts

; DlTrim - only the newest DR_KEEPDONE finished records stay
DlTrim:
	movem.l	d2/a2,-(sp)
	moveq	#0,d2
	lea	g_DlRecs(a4),a2		; a2 = the link to the record (dr_Next
.l:	move.l	(a2),d0			;  is its first long)
	beq.s	.x
	move.l	d0,a1
	cmp.l	#DRS_DONE,dr_State(a1)
	bne.s	.n
	addq.l	#1,d2
	cmp.l	#DR_KEEPDONE,d2
	bls.s	.n
	move.l	dr_Next(a1),(a2)	; out
	jsr	Free
	bra.s	.l
.n:	move.l	a1,a2
	bra.s	.l
.x:	movem.l	(sp)+,d2/a2
	rts

;--------------------------------------------------------------------
; DlRecFind - the record numbered d0
; Out: d0 = it or 0 (CCR set)
;--------------------------------------------------------------------
DlRecFind:
	move.l	g_DlRecs(a4),a0
.l:	move.l	a0,d1
	beq.s	.x
	cmp.l	dr_Id(a0),d0
	beq.s	.x
	move.l	dr_Next(a0),a0
	bra.s	.l
.x:	move.l	d1,d0
	rts

; DlUnlink - record a0 out of the list and freed (if it is there)
DlUnlink:
	lea	g_DlRecs(a4),a1
.l:	move.l	(a1),d0
	beq.s	.x
	cmp.l	d0,a0
	beq.s	.out
	move.l	d0,a1
	bra.s	.l
.out:	move.l	dr_Next(a0),(a1)
	move.l	a0,a1
	jmp	Free
.x:	rts

;--------------------------------------------------------------------
; DlRecsLoad - (the start) the records from ENVARC:Velox/Downloads, in
; their order; one that was downloading when Velox ended is stopped.
; (A first line "vxdl1".)  A line: "STATE BYTES LENGTH+1 FLAGS ERROR", then tab-separated the
; ETag, Last-Modified, file and URL.
;--------------------------------------------------------------------
DlRecsLoad:
	movem.l	d2-d7/a2-a3,-(sp)
	move.l	#DLLINE_MAX,d0
	jsr	Alloc
	beq	.x
	move.l	d0,a3			; a3 = a line
	lea	DlFile(pc),a0
	move.l	a0,d1
	move.l	#MODE_OLDFILE,d2
	DOS	Open
	move.l	d0,d7			; d7 = the file
	beq	.free
	bsr	.line			; "VXDL1"
	beq	.close
	move.l	a3,a0
	lea	DlMagic(pc),a1
	jsr	StrIPrefix
	beq	.close
	lea	g_DlRecs(a4),a2		; a2 = the last record's link
.rec:	bsr	.line
	beq	.close
	move.l	a3,a0			; the numbers
	jsr	ParseDec
	move.l	d0,d2			; d2 = state
	addq.l	#1,a0
	jsr	ParseDec
	move.l	d0,d3			; d3 = bytes
	addq.l	#1,a0
	jsr	ParseDec
	subq.l	#1,d0
	move.l	d0,d4			; d4 = length
	addq.l	#1,a0
	jsr	ParseDec
	move.l	d0,d5			; d5 = flags
	addq.l	#1,a0
	jsr	ParseDec
	move.l	d0,d6			; d6 = error
	cmp.b	#9,(a0)+		; (a tab after them)
	bne.s	.rec
	bsr	DlField			; the strings: a0 ETag, a1 after
	move.l	a0,-(sp)
	move.l	a1,a0
	bsr	DlField			; Last-Modified
	move.l	a0,-(sp)
	move.l	a1,a0
	bsr	DlField			; file
	move.l	a0,-(sp)
	move.l	a1,a0
	bsr	DlField			; URL
	move.l	a0,-(sp)
	jsr	StrLen
	tst.l	d0
	beq.s	.skip			; (no URL: not one)
	add.l	#DR_SIZEOF+1,d0
	jsr	Alloc
	beq.s	.skip
	move.l	d0,(a2)			; at the end of the list
	move.l	d0,a2
	addq.l	#1,g_DlIdNext(a4)
	move.l	g_DlIdNext(a4),dr_Id(a2)
	cmp.l	#DRS_RUN,d2		; (it was running: stopped)
	bne.s	.st
	moveq	#DRS_STOP,d2
.st:	move.l	d2,dr_State(a2)
	move.l	d3,dr_Bytes(a2)
	move.l	d4,dr_Length(a2)
	and.l	#~DRF_MOVING,d5		; (not moving any more)
	move.l	d5,dr_Flags(a2)
	move.l	d6,dr_Error(a2)
	move.l	(sp),a0			; URL
	lea	dr_Url(a2),a1
	jsr	StrCopy
	move.l	4(sp),a0		; file
	lea	dr_Path(a2),a1
	move.l	#255,d0
	jsr	StrCopyN
	move.l	8(sp),a0		; Last-Modified
	lea	dr_LastMod(a2),a1
	moveq	#LASTMOD_MAX-1,d0
	jsr	StrCopyN
	move.l	12(sp),a0		; ETag
	lea	dr_ETag(a2),a1
	move.l	#ETAG_MAX-1,d0
	jsr	StrCopyN
.skip:	lea	16(sp),sp
	bra	.rec
.close:	move.l	d7,d1
	DOS	Close
.free:	move.l	a3,a1
	jsr	Free
.x:	movem.l	(sp)+,d2-d7/a2-a3
	rts
; .line - the next line into a3; Out: d0 = 0 at the end (CCR set)
.line:	move.l	d7,d1
	move.l	a3,d2
	move.l	#DLLINE_MAX-1,d3
	DOS	FGets
	tst.l	d0
	rts

; DlField - the field at a0 (up to a tab, a newline or the end) ended
; with a NUL; Out: a0 = it, a1 = the next one
DlField:
	move.l	a0,a1
.l:	move.b	(a1),d0
	beq.s	.x
	cmp.b	#9,d0
	beq.s	.e
	cmp.b	#10,d0
	beq.s	.e
	addq.l	#1,a1
	bra.s	.l
.e:	clr.b	(a1)+
.x:	rts

;--------------------------------------------------------------------
; DlRecsSave - the records to ENVARC:Velox/Downloads
;--------------------------------------------------------------------
DlRecsSave:
	movem.l	d2-d4/a2-a3,-(sp)
	lea	DlFile(pc),a0
	move.l	a0,d1
	move.l	#MODE_NEWFILE,d2
	DOS	Open
	move.l	d0,d4			; d4 = the file
	beq	.x
	lea	DlMagic(pc),a0
	bsr	.str
	moveq	#10,d0
	bsr	.chr
	move.l	g_DlRecs(a4),a2
.rec:	move.l	a2,d0
	beq.s	.close
	move.l	dr_State(a2),d0
	bsr	.num
	move.l	dr_Bytes(a2),d0
	bsr	.num
	move.l	dr_Length(a2),d0
	addq.l	#1,d0
	bsr	.num
	move.l	dr_Flags(a2),d0
	bsr	.num
	move.l	dr_Error(a2),d0
	lea	-12(sp),sp		; (the last: no blank after it)
	move.l	sp,a0
	jsr	FmtUDec
	move.l	sp,a0
	bsr.s	.str
	lea	12(sp),sp
	lea	dr_ETag(a2),a0
	bsr.s	.tab
	lea	dr_LastMod(a2),a0
	bsr.s	.tab
	lea	dr_Path(a2),a0
	bsr.s	.tab
	lea	dr_Url(a2),a0
	bsr.s	.tab
	moveq	#10,d0
	bsr.s	.chr
	move.l	dr_Next(a2),a2
	bra.s	.rec
.close:	move.l	d4,d1
	DOS	Close
.x:	movem.l	(sp)+,d2-d4/a2-a3
	rts
; .num - d0 and a blank
.num:	lea	-12(sp),sp
	move.l	sp,a0
	jsr	FmtUDec
	move.b	#' ',(a0)+
	clr.b	(a0)
	move.l	sp,a0
	bsr.s	.str
	lea	12(sp),sp
	rts
; .tab - a tab, then the string at a0
.tab:	move.l	a0,a3
	moveq	#9,d0
	bsr.s	.chr
	move.l	a3,a0
; .str - the string at a0
.str:	move.l	d4,d1
	move.l	a0,d2
	DOS	FPuts
	rts
; .chr - the character d0
.chr:	move.l	d4,d1
	move.l	d0,d2
	DOS	FPutC
	rts

;--------------------------------------------------------------------
; DlFreeName - (nav.s NavHead) the download's file: g_DownloadName in
; the download folder, or NAME_1.EXT, NAME_2.EXT ... if that is taken
; Out: g_DlPath
;--------------------------------------------------------------------
DlFreeName:
	movem.l	d2-d4/a2,-(sp)
	moveq	#0,d4			; d4 = the number added (0: none)
.try:	lea	g_DownloadDir(a4),a0
	lea	g_DlPath(a4),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	g_DownloadName(a4),a0	; the name (and the number) in
	lea	g_UrlTmp2(a4),a1	; g_UrlTmp2
	tst.l	d4
	bne.s	.num
	jsr	StrCopy
	bra.s	.add
.num:	move.l	a0,a2			; up to its last '.' (its extension)
	suba.l	a1,a1
.d:	move.b	(a2)+,d0
	beq.s	.de
	cmp.b	#'.',d0
	bne.s	.d
	lea	-1(a2),a1
	bra.s	.d
.de:	move.l	a1,d0
	bne.s	.cp
	lea	-1(a2),a1		; (none: at the end)
.cp:	move.l	a1,a2			; a2 = the extension
	lea	g_UrlTmp2(a4),a1
.c:	cmp.l	a0,a2
	beq.s	.n
	move.b	(a0)+,(a1)+
	bra.s	.c
.n:	move.b	#'_',(a1)+
	move.l	a1,a0
	move.l	d4,d0
	jsr	FmtUDec
	move.l	a0,a1
	move.l	a2,a0
	jsr	StrCopy
.add:	lea	g_DlPath(a4),a0
	move.l	a0,d1
	lea	g_UrlTmp2(a4),a0
	move.l	a0,d2
	move.l	#256,d3
	DOS	AddPart
	lea	g_DlPath(a4),a0		; there already?
	move.l	a0,d1
	moveq	#ACCESS_READ,d2
	DOS	Lock
	tst.l	d0
	beq.s	.x
	move.l	d0,d1
	DOS	UnLock
	addq.l	#1,d4
	cmp.l	#99,d4			; (99 taken: the last one replaced)
	bls	.try
.x:	movem.l	(sp)+,d2-d4/a2
	rts

;--------------------------------------------------------------------
; DlPage - (nav.s AboutPage, after GenStart) about:downloads: the folder,
; then each download: its file, its address, how far it is (a
; <progress dl=N> while it runs), and what can be done with it
;--------------------------------------------------------------------
DlPage:
	move.l	a2,-(sp)
	moveq	#0,d0			; (for tests: how many, then each)
	move.l	g_DlRecs(a4),a2
.cnt:	move.l	a2,d1
	beq.s	.cd
	addq.l	#1,d0
	move.l	dr_Next(a2),a2
	bra.s	.cnt
.cd:	lea	LogPage(pc),a0
	suba.l	a1,a1
	jsr	LogEvent
	lea	PgHead(pc),a1
	jsr	Gen
	lea	g_DownloadDir(a4),a1
	jsr	GenEsc
	lea	PgHead2(pc),a1
	jsr	Gen
	move.l	g_DlRecs(a4),a2
	move.l	a2,d0
	bne.s	.t
	lea	PgNone(pc),a1
	jsr	Gen
	bra.s	.end
.t:	lea	PgTable(pc),a1
	jsr	Gen
.r:	move.l	a2,d0
	beq.s	.te
	bsr.s	PageRec
	move.l	dr_Next(a2),a2
	bra.s	.r
.te:	lea	PgTableEnd(pc),a1
	jsr	Gen
.end:	lea	PgEnd(pc),a1
	jsr	Gen
	move.l	(sp)+,a2
	rts

; PageRec - (DlPage) record a2 as a row of the table
PageRec:
	move.l	d2,-(sp)
	lea	LogItem(pc),a0		; (for tests: "dlitem PATH STATE")
	lea	dr_Path(a2),a1
	move.l	dr_State(a2),d0
	jsr	LogEvent
	lea	PgRow(pc),a1		; its file's name, the file, the URL
	jsr	Gen
	lea	dr_Path(a2),a0
	move.l	a0,d1
	DOS	FilePart
	move.l	d0,a1
	jsr	GenEsc
	lea	PgRow2(pc),a1
	jsr	Gen
	lea	dr_Path(a2),a1
	jsr	GenEsc
	lea	PgBr(pc),a1
	jsr	Gen
	lea	dr_Url(a2),a1
	jsr	GenEsc
	lea	PgRow3(pc),a1
	jsr	Gen
	move.l	dr_State(a2),d2
	cmp.l	#DRS_RUN,d2
	bne.s	.nrun
	btst	#1,dr_Flags+3(a2)	; (DRF_MOVING) its file moved: where to
	beq.s	.bar
	bsr	GenMoving
.bar:	lea	PgBar(pc),a1		; running: its bar
	jsr	Gen
	move.l	dr_Id(a2),d0
	bsr	GenNum
	lea	PgBar2(pc),a1
	jsr	Gen
	bra.s	.acts
.nrun:	cmp.l	#DRS_DONE,d2
	bne.s	.nd
	lea	PgDone(pc),a1		; "Done: 40 KB"
	jsr	Gen
	move.l	dr_Bytes(a2),d0
	bsr	GenKB
	bra.s	.acts
.nd:	lea	PgStopped(pc),a1	; "Stopped", "Failed: why"; how far
	move.l	dr_Error(a2),d0
	beq.s	.st
	jsr	ErrorText
	move.l	a0,-(sp)
	lea	PgFailed(pc),a1
	jsr	Gen
	move.l	(sp)+,a1
	jsr	GenEsc
	lea	PgColon(pc),a1
.st:	jsr	Gen
	move.l	dr_Bytes(a2),d0
	bsr	GenKB
	move.l	dr_Length(a2),d0
	ble.s	.acts
	lea	PgOf(pc),a1
	jsr	Gen
	move.l	dr_Length(a2),d0
	bsr	GenKB
.acts:	lea	PgActs(pc),a1		; what can be done
	jsr	Gen
	cmp.l	#DRS_RUN,d2
	bne.s	.nrun2
	lea	VStop(pc),a0
	lea	LStop(pc),a1
	bsr	GenAct
	bra.s	.ae
.nrun2:	cmp.l	#DRS_DONE,d2
	beq.s	.rm
	btst	#0,dr_Flags+3(a2)	; (DRF_RANGES) part of it there and
	beq.s	.nres			; the server takes ranges: Resume
	tst.l	dr_Bytes(a2)
	beq.s	.nres
	lea	VResume(pc),a0
	lea	LResume(pc),a1
	bsr	GenAct
	lea	PgSep(pc),a1
	jsr	Gen
.nres:	lea	VRestart(pc),a0
	lea	LRestart(pc),a1
	bsr	GenAct
	lea	PgSep(pc),a1
	jsr	Gen
.rm:	lea	VMove(pc),a0
	lea	LMove(pc),a1
	bsr	GenAct
	lea	PgSep(pc),a1
	jsr	Gen
	lea	VRemove(pc),a0
	lea	LRemove(pc),a1
	bsr	GenAct
.ae:	lea	PgRowEnd(pc),a1
	jsr	Gen
	move.l	(sp)+,d2
	rts

; GenAct - (PageRec) a link about:dl?VERB=N (verb a0 with its "=", label
; a1) for record a2
GenAct:
	movem.l	a0-a1,-(sp)
	lea	PgAct(pc),a1
	jsr	Gen
	move.l	(sp),a1
	jsr	Gen
	move.l	dr_Id(a2),d0
	bsr.s	GenNum
	lea	PgAct2(pc),a1
	jsr	Gen
	move.l	4(sp),a1
	jsr	Gen
	lea	PgAct3(pc),a1
	jsr	Gen
	addq.l	#8,sp
	rts

; GenKB - d0 bytes as "N KB" (rounded up)
GenKB:
	add.l	#1023,d0
	moveq	#10,d1
	lsr.l	d1,d0
	bsr.s	GenNum
	lea	PgKB(pc),a1
	jmp	Gen

; GenNum - d0 in decimal
GenNum:
	lea	-12(sp),sp
	move.l	sp,a0
	jsr	FmtUDec
	move.l	sp,a1
	jsr	Gen
	lea	12(sp),sp
	rts

;--------------------------------------------------------------------
; DlAction - (nav.s NavGo: about:dl?..., the Downloads page's links)
; stop=N, restart=N, resume=N, remove=N (from the list; the file
; stays), clear (the finished ones); then the records are saved, the
; page made anew
; In: a0 = what follows "about:dl?"
;--------------------------------------------------------------------
DlAction:
	movem.l	d2/a2,-(sp)
	move.l	a0,a2
	lea	VFolder(pc),a1
	jsr	StrIPrefix
	beq.s	.nf
	bsr	DlFolder
	bra	.dirty
.nf:	move.l	a2,a0
	lea	VClear(pc),a1
	jsr	StrIPrefix
	bne.s	.clear
	moveq	#0,d2			; d2 = the verb's number
	lea	Verbs(pc),a1
.v:	tst.b	(a1)
	beq.s	.x			; (none known)
	move.l	a2,a0
	move.l	a1,-(sp)
	jsr	StrIPrefix
	movem.l	(sp)+,a1
	bne.s	.got
.nv:	tst.b	(a1)+
	bne.s	.nv
	addq.l	#1,d2
	bra.s	.v
.got:	jsr	ParseDec		; its record
	bsr	DlRecFind
	beq.s	.x
	move.l	d0,a0
	tst.l	d2
	beq.s	.stop
	cmp.l	#1,d2
	beq.s	.restart
	cmp.l	#3,d2
	beq.s	.resume
	cmp.l	#4,d2
	beq.s	.move
	cmp.l	#DRS_RUN,dr_State(a0)	; remove (not while it runs)
	beq.s	.x
	bsr	DlUnlink
	bra.s	.dirty
.stop:	jsr	DlStopRec
	bra.s	.dirty
.restart:
	jsr	DlRestart
	bra.s	.dirty
.resume:
	jsr	DlResume
	bra.s	.dirty
.move:	jsr	DlMove
	bra.s	.dirty
.clear:	lea	g_DlRecs(a4),a2		; every finished one out
.c:	move.l	(a2),d0
	beq.s	.dirty
	move.l	d0,a0
	cmp.l	#DRS_DONE,dr_State(a0)
	bne.s	.cn
	move.l	dr_Next(a0),(a2)
	move.l	a0,a1
	jsr	Free
	bra.s	.c
.cn:	move.l	a0,a2
	bra.s	.c
.dirty:	moveq	#1,d0
	move.l	d0,g_DlDirty(a4)
.x:	movem.l	(sp)+,d2/a2
	rts

; GenMoving - (PageRec) record a2's file being moved: "Moving to PATH"
; (its slot's dl_Path)
GenMoving:
	lea	g_Dls(a4),a0
	moveq	#DL_MAX-1,d0
.e:	tst.l	dl_State(a0)
	beq.s	.n
	cmp.l	dl_Rec(a0),a2
	beq.s	.got
.n:	lea	DL_SIZEOF(a0),a0
	dbf	d0,.e
	rts
.got:	move.l	a0,-(sp)
	lea	PgMoving(pc),a1
	jsr	Gen
	move.l	(sp)+,a1
	lea	dl_Path(a1),a1
	jsr	GenEsc
	lea	PgBr(pc),a1
	jmp	Gen

;--------------------------------------------------------------------
; DlFolder - (DlAction: Change...) the download folder: asked for (the
; ASL requester, drawers only), then kept in Velox/DownloadDir (ENVARC
; too: it wins over the DOWNLOADDIR tool type)
;--------------------------------------------------------------------
DlFolder:
	movem.l	d2-d4/a2,-(sp)
	lea	-256(sp),sp		; g_DlPath kept (the shown tab's loader
	lea	g_DlPath(a4),a0		; may use it)
	move.l	sp,a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	g_DownloadDir(a4),a0
	suba.l	a1,a1
	lea	FolderTitle(pc),a2
	jsr	AskPathIn
	ble.s	.back
	lea	g_DlPath(a4),a0
	tst.b	(a0)
	beq.s	.back
	lea	g_DownloadDir(a4),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	VarDlDir(pc),a0
	move.l	a0,d1
	lea	g_DownloadDir(a4),a0
	move.l	a0,d2
	moveq	#-1,d3			; (NUL terminated)
	move.l	#$1100,d4		; GVF_GLOBAL_ONLY|GVF_SAVE_VAR
	DOS	SetVar
	moveq	#1,d0
	move.l	d0,g_DlDirEnv(a4)
	lea	LogFolder(pc),a0	; (for tests)
	lea	g_DownloadDir(a4),a1
	moveq	#0,d0
	jsr	LogEvent
.back:	move.l	sp,a0
	lea	g_DlPath(a4),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	256(sp),sp
	movem.l	(sp)+,d2-d4/a2
	rts

;--------------------------------------------------------------------
; DlBar - (gui.s, <progress dl=N>) how far download N is
; In:  d0 = N
; Out: d0 = 0..4096, -1 not known; a0 = its label ("12 of 40 KB") or 0
;--------------------------------------------------------------------
DlBar:
	movem.l	d2/a2,-(sp)
	bsr	DlRecFind
	beq.s	.none
	move.l	d0,a2
	lea	g_DlBarBuf(a4),a0	; the label
	move.l	dr_Bytes(a2),d0
	bsr.s	.kb
	move.l	dr_Length(a2),d0
	ble.s	.k
	lea	SOf(pc),a1
.of:	move.b	(a1)+,(a0)+
	bne.s	.of
	subq.l	#1,a0
	move.l	dr_Length(a2),d0
	bsr.s	.kb
.k:	lea	SKB(pc),a1
.kc:	move.b	(a1)+,(a0)+
	bne.s	.kc
	moveq	#-1,d0			; how far: not known
	move.l	dr_Length(a2),d1
	ble.s	.lab
	move.l	dr_Bytes(a2),d0
	cmp.l	d1,d0
	bls.s	.f
	move.l	d1,d0
.f:	mulu.l	#4096,d2:d0
	divu.l	d1,d2:d0
.lab:	lea	g_DlBarBuf(a4),a0
	bra.s	.x
.none:	moveq	#-1,d0
	suba.l	a0,a0
.x:	movem.l	(sp)+,d2/a2
	rts
; .kb - d0 bytes in KB (rounded up) at a0 (advanced)
.kb:	add.l	#1023,d0
	moveq	#10,d1
	lsr.l	d1,d0
	jmp	FmtUDec

;--------------------------------------------------------------------
; DlTabShow - (the Dls button) the Downloads tab shown, opened if
; there is none
;--------------------------------------------------------------------
DlTabShow:
	lea	DlTabName(pc),a0
	jsr	TabByName
	bmi.s	.new
	jmp	TabShow
.new:	lea	DlTabUrl(pc),a0
	lea	DlTabName(pc),a1
	moveq	#1,d0
	jmp	TabNew

;--------------------------------------------------------------------
; DlTabWork - (dl.s DlWork, the event loop) a download began: the
; Downloads tab opened behind, if there is none; the records changed:
; saved, and the tab's page made anew (if it shows about:downloads and
; loads nothing).  Another tab may be in G after it.
;--------------------------------------------------------------------
DlTabWork:
	tst.l	g_DlNew(a4)
	beq.s	.d
	clr.l	g_DlNew(a4)
	lea	DlTabName(pc),a0
	jsr	TabByName
	bpl.s	.d
	lea	DlTabUrl(pc),a0
	lea	DlTabName(pc),a1
	moveq	#0,d0
	jsr	TabNew
.d:	tst.l	g_DlDirty(a4)
	beq.s	.x
	clr.l	g_DlDirty(a4)
	bsr	DlRecsSave
	lea	DlTabName(pc),a0
	jsr	TabByName
	bmi.s	.x
	jsr	TabSelect
	beq.s	.x
	jsr	TaskBusy		; (loading it: it comes as it is now)
	bne.s	.x
	lea	g_PageUrl(a4),a0
	lea	DlTabUrl(pc),a1
	jsr	StrIPrefix
	beq.s	.x
	jmp	NavReload
.x:	rts

LogPage:	dc.b	"dlpage",0
LogItem:	dc.b	"dlitem",0
LogFolder:	dc.b	"dlfolder",0
DlTabName:	dc.b	1,"downloads",0		; (no page names a tab so)
DlTabUrl:	dc.b	"about:downloads",0
DlFile:		dc.b	"ENVARC:Velox/Downloads",0
DlMagic:	dc.b	"vxdl1",0		; (lower case: StrIPrefix)
SOf:		dc.b	" of ",0
SKB:		dc.b	" KB",0
VClear:		dc.b	"clear",0
Verbs:					; (DlAction's order)
VStop:		dc.b	"stop=",0
VRestart:	dc.b	"restart=",0
VRemove:	dc.b	"remove=",0
VResume:	dc.b	"resume=",0
VMove:		dc.b	"move=",0
		dc.b	0
VFolder:	dc.b	"folder",0
LStop:		dc.b	"Stop",0
LRestart:	dc.b	"Restart",0
LRemove:	dc.b	"Remove",0
LResume:	dc.b	"Resume",0
LMove:		dc.b	"Move...",0
PgMoving:	dc.b	"Moving to ",0
FolderTitle:	dc.b	"The download folder",0
VarDlDir:	dc.b	"Velox/DownloadDir",0
PgHead:		dc.b	"<html><head><title>Downloads</title></head><body>"
		dc.b	"<h2>Downloads</h2><p>Saved in <b>",0
PgHead2:	dc.b	'</b> (<a href="about:dl?folder">Change...</a>) | '
		dc.b	'<a href="about:dl?clear">Clear finished</a></p>',0
PgNone:		dc.b	"<p>Nothing downloaded yet.</p>",0
PgTable:	dc.b	'<table width="100%" cellpadding="3">',0
PgTableEnd:	dc.b	"</table>",0
PgEnd:		dc.b	"</body></html>",0
PgRow:		dc.b	"<tr><td><b>",0
PgRow2:		dc.b	"</b><br><small>",0
PgBr:		dc.b	"<br>",0
PgRow3:		dc.b	"</small><br>",0
PgBar:		dc.b	'<progress dl="',0
PgBar2:		dc.b	'" style="width: 100%"></progress>',0
PgDone:		dc.b	"Done: ",0
PgStopped:	dc.b	"Stopped: ",0
PgFailed:	dc.b	"Failed (",0
PgColon:	dc.b	"): ",0
PgOf:		dc.b	" of ",0
PgKB:		dc.b	" KB",0
PgActs:		dc.b	'</td><td align="right" valign="top" nowrap>',0
PgSep:		dc.b	" | ",0
PgAct:		dc.b	'<a href="about:dl?',0
PgAct2:		dc.b	'">',0
PgAct3:		dc.b	"</a>",0
PgRowEnd:	dc.b	"</td></tr>",0
	even
