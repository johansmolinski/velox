;
; dl.s - downloads in the background
;
; A file to save (nav.s NavHead: asked for first) is the body of the
; response its tab's loader is reading.  DlDetach hands it to a loader
; of its own, and the tab is free at once: an HTTP response's
; connection goes with it (its body read on from there: HttpBody); an
; FTP file is fetched again (vecto.library's transfer cannot change
; hands).  That loader runs in a slot, TAB_MAX + k: a tab's record and
; globals that are in no tab strip, scheduled as a tab behind is
; (task.s), with g_Dls+k shared with the event loop.  DlWork (event
; loop) starts the slots, frees those that ended, and shows their
; progress and their end in the shown tab's status line (when that
; one loads nothing: its own messages come first).
;

	include	"velox.i"

	xdef	DlDetach,DlWork,DlStopAll,DlQuitOk,DlStopRec,DlRestart,DlResume
	xdef	DlFromStart,DlMove
	xref	AskPathIn,Alloc,Free
	xref	TabSlot,TabDrop,TabSelect,TabBase,TaskStart,TaskNow
	xref	DlTabWork,NavStop,TaskPoll
	xref	HttpGet,HttpBody,ConnClose,DlEnd,Alloc,LogEvent,GuiStatus
	xref	StrCopy,StrCopyN,FmtUDec,BufFree

	section	code,code

;--------------------------------------------------------------------
; DlDetach - (a tab's loader: HttpReadResponse, FTP's DataHook) its
; download, g_DlFH to g_DlPath, goes into the background if there is
; room: from connection a0 (the body comes next; g_Resp has the
; headers), or fetched again (a0 = 0: g_Resp+r_Url)
; Out: d0 = 1 if it went (the connection left is an empty one), 0 if
;      not: the tab's loader reads it (CCR set)
;--------------------------------------------------------------------
DlDetach:
	movem.l	a2-a3,-(sp)
	move.l	a0,a3
	tst.l	g_DlSlot(a4)		; (one already: it is one)
	bne.s	.no
	lea	g_Dls(a4),a2		; a free entry
	moveq	#DL_MAX-1,d0
.f:	tst.l	dl_State(a2)
	beq.s	.free
	lea	DL_SIZEOF(a2),a2
	dbf	d0,.f
	bra.s	.no
.free:	move.l	a3,d0
	beq.s	.nc
	move.l	#CONN_SIZEOF,d0		; the connection: it goes as a copy,
	jsr	Alloc			; the one left nothing to close (its
	beq.s	.no			; loader frees it)
	move.l	d0,a1
	move.l	a3,a0
	move.w	#CONN_SIZEOF/4-1,d1
.cp:	move.l	(a0)+,(a1)+
	dbf	d1,.cp
	moveq	#-1,d1
	move.l	d1,c_Sock(a3)
	clr.l	c_SSL(a3)
	clr.l	c_File(a3)
.nc:	move.l	d0,dl_Conn(a2)
	move.l	g_DlFH(a4),dl_FH(a2)
	move.l	g_Resp+r_Length(a4),dl_Length(a2)
	move.l	g_Resp+r_Chunked(a4),dl_Chunked(a2)
	move.l	g_Resp+r_ConnHdr(a4),dl_ConnHdr(a2)
	clr.l	dl_Bytes(a2)
	move.l	g_DlRec(a4),dl_Rec(a2)	; (its record goes with it)
	clr.l	g_DlRec(a4)
	clr.l	dl_Offset(a2)		; (from its start)
	clr.b	dl_IfRange(a2)
	clr.l	dl_Kind(a2)		; (DLK_GET)
	lea	g_DlPath(a4),a0
	lea	dl_Path(a2),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	g_Resp+r_Url(a4),a0
	lea	dl_Url(a2),a1
	move.l	#URL_MAX-1,d0
	jsr	StrCopyN
	moveq	#DL_QUEUED,d0
	move.l	d0,dl_State(a2)
	addq.l	#1,g_DlCount(a4)
	lea	LogBg(pc),a0		; (for tests)
	lea	dl_Path(a2),a1
	move.l	#$80000000,d0
	jsr	LogEvent
	moveq	#1,d0
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,a2-a3
	rts

;--------------------------------------------------------------------
; DlWork - (event loop) the downloads handed over get their loaders,
; those that ended are freed; their messages, and now and then their
; progress, go to the shown tab's status line.  The shown tab is in G
; after, if G changed.
;--------------------------------------------------------------------
DlWork:
	tst.l	g_DlCount(a4)
	bne.s	.go
	tst.l	g_DlMsgNew(a4)
	bne.s	.go
	tst.l	g_DlDirty(a4)
	bne.s	.go
	tst.l	g_DlNew(a4)
	bne.s	.go
	rts
.go:	movem.l	d2-d3/a2,-(sp)
	moveq	#0,d3			; d3 = 1: G changed
	tst.l	g_DlDirty(a4)		; the Downloads tab: opened, made anew
	bne.s	.tab
	tst.l	g_DlNew(a4)
	beq.s	.nt
.tab:	jsr	DlTabWork
	moveq	#1,d3
.nt:
	lea	g_Dls(a4),a2
	moveq	#0,d2			; d2 = k
.e:	move.l	dl_State(a2),d0
	cmp.l	#DL_QUEUED,d0
	bne.s	.nq
	bsr	DlStart
	moveq	#1,d3
	bra.s	.n
.nq:	cmp.l	#DL_DONE,d0
	bne.s	.n
	bsr	DlFree
	moveq	#1,d3
.n:	lea	DL_SIZEOF(a2),a2
	addq.l	#1,d2
	cmp.l	#DL_MAX,d2
	blo.s	.e
	tst.l	g_DlMsgNew(a4)		; one ended: said
	bne.s	.msg
	tst.l	g_DlCount(a4)		; going on: how far, twice a second
	beq.s	.back
	jsr	TaskNow
	move.l	d0,d1
	sub.l	g_DlShowT(a4),d1
	bmi.s	.due			; (past midnight)
	cmp.l	#25,d1
	blo.s	.back
.due:	move.l	d0,g_DlShowT(a4)
	move.l	g_TabFront(a4),d0	; (not while the shown tab loads)
	jsr	TabBase
	tst.l	g_TkState-g_TabA(a0)
	bne.s	.back
	bsr.s	.front
	beq.s	.x
	tst.l	g_HoverLink(a4)		; (nor over a link's address)
	bne.s	.x
	bsr	DlProgText
	move.l	a0,-(sp)
	move.l	a0,a1			; (for tests)
	lea	LogProg(pc),a0
	move.l	#$80000000,d0
	jsr	LogEvent
	move.l	(sp)+,a0
	jsr	GuiStatus
	bra.s	.x
.msg:	bsr.s	.front
	beq.s	.x
	clr.l	g_DlMsgNew(a4)
	lea	g_DlMsg(a4),a0
	jsr	GuiStatus
	bra.s	.x
.back:	tst.l	d3
	beq.s	.x
	bsr.s	.front
.x:	movem.l	(sp)+,d2-d3/a2
	rts
.front:	move.l	g_TabFront(a4),d0
	jmp	TabSelect

; DlStart - (DlWork) entry a2 (k = d2) handed over: its slot, its
; loader (DlRun)
DlStart:
	move.l	d2,d0
	add.l	#TAB_MAX,d0
	jsr	TabSlot
	beq.s	.mem
	move.l	a2,g_DlSlot(a4)
	move.l	dl_FH(a2),g_DlFH(a4)	; (the slot's now: DlEnd closes it)
	clr.l	dl_FH(a2)
	move.l	dl_Rec(a2),g_DlRec(a4)	; (and its record: DlEnd says how it
					;  ended; dl_Rec stays: DlStopRec)
	move.l	dl_Offset(a2),g_DlOffset(a4)	; (resumed: from there)
	lea	dl_IfRange(a2),a0
	lea	g_DlIfRange(a4),a1
	move.l	#ETAG_MAX-1,d0
	jsr	StrCopyN
	clr.l	g_DlBytes(a4)
	lea	dl_Path(a2),a0
	lea	g_DlPath(a4),a1
	move.l	#255,d0
	jsr	StrCopyN
	moveq	#DL_RUN,d0
	move.l	d0,dl_State(a2)
	lea	DlRun(pc),a0
	jsr	TaskStart
	bne.s	.x
	SETERR	ERR_NOMEM		; no stack: it ends here
	move.l	dl_Conn(a2),a0
	clr.l	dl_Conn(a2)
	jsr	ConnClose
	moveq	#0,d0
	jsr	DlEnd
	moveq	#DL_DONE,d0
	move.l	d0,dl_State(a2)
.x:	rts
.mem:	bsr	DlCancel		; no slot (memory): it ends
	lea	MsgDlMem(pc),a0
	lea	g_DlMsg(a4),a1
	jsr	StrCopy
	moveq	#1,d0
	move.l	d0,g_DlMsgNew(a4)
	rts

; DlFree - (event loop) entry a2 (k = d2): its slot goes (its loader
; stopped first, if it still runs: the file deleted)
DlFree:
	move.l	d2,d0
	add.l	#TAB_MAX,d0
	jsr	TabDrop
	beq.s	.x			; (no memory to bring it in: later)
	clr.l	dl_Rec(a2)
	clr.l	dl_State(a2)
	subq.l	#1,g_DlCount(a4)
.x:	rts

; DlCancel - entry a2, never started, goes: its connection closed, its
; file kept (empty) and its record stopped
DlCancel:
	cmp.l	#DLK_MOVE,dl_Kind(a2)	; a move not begun: the record as it
	bne.s	.get			; was
	bsr.s	MoveBack
	clr.l	dl_Rec(a2)
	clr.l	dl_State(a2)
	subq.l	#1,g_DlCount(a4)
	moveq	#1,d0
	move.l	d0,g_DlDirty(a4)
	rts
.get:	move.l	dl_Conn(a2),a0
	clr.l	dl_Conn(a2)
	jsr	ConnClose
	move.l	dl_FH(a2),d1
	clr.l	dl_FH(a2)
	DOS	Close
	move.l	dl_Rec(a2),d0
	beq.s	.nr
	clr.l	dl_Rec(a2)
	move.l	d0,a0
	moveq	#DRS_STOP,d0
	move.l	d0,dr_State(a0)
	moveq	#1,d0
	move.l	d0,g_DlDirty(a4)
.nr:	lea	LogDlStop(pc),a0
	lea	dl_Path(a2),a1
	moveq	#0,d0
	jsr	LogEvent
	clr.l	dl_State(a2)
	subq.l	#1,g_DlCount(a4)
	rts

;--------------------------------------------------------------------
; DlRun - (the loader of a download's slot) the file: the body from the
; connection handed over, or fetched again (FTP); then DlEnd
;--------------------------------------------------------------------
DlRun:
	movem.l	d2/a2,-(sp)
	move.l	g_DlSlot(a4),a2
	cmp.l	#DLK_MOVE,dl_Kind(a2)	; a file moved: copied
	bne.s	.get
	bsr	DlCopy
	moveq	#DL_DONE,d0
	move.l	d0,dl_State(a2)
	movem.l	(sp)+,d2/a2
	rts
.get:
	lea	DlProg(pc),a0
	move.l	a0,g_ProgressHook(a4)
	move.l	dl_Conn(a2),d0
	beq.s	.again
	clr.l	dl_Conn(a2)		; (its own now)
	move.l	d0,-(sp)
	move.l	#200,g_Resp+r_Status(a4)
	move.l	dl_Length(a2),g_Resp+r_Length(a4)
	move.l	dl_Chunked(a2),g_Resp+r_Chunked(a4)
	move.l	dl_ConnHdr(a2),g_Resp+r_ConnHdr(a4)
	move.l	(sp),a0
	jsr	HttpBody
	move.l	d0,d2
	move.l	(sp)+,a0
	jsr	ConnClose
	tst.l	d2			; all of it?  (the connection may end
	beq.s	.end			; before)
	move.l	dl_Length(a2),d0
	bmi.s	.end
	cmp.l	g_DlBytes(a4),d0
	beq.s	.end
	SETERR	ERR_RECV
	moveq	#0,d2
	bra.s	.end
.again:	lea	dl_Url(a2),a0
	jsr	HttpGet
	move.l	d0,d2
.end:	move.l	d2,d0
	jsr	DlEnd
	lea	g_Resp+r_Body(a4),a0
	jsr	BufFree
	moveq	#DL_DONE,d0		; (DlWork frees the slot)
	move.l	d0,dl_State(a2)
	movem.l	(sp)+,d2/a2
	rts

; DlProg - (g_ProgressHook of a download) d0 bytes of d1 (-1: not
; known) so far, into its entry
; Out: d0 = 1 to stop (CCR set)
DlProg:
	add.l	g_DlOffset(a4),d0	; (resumed: the file had those)
	tst.l	d1
	bmi.s	.l
	add.l	g_DlOffset(a4),d1
.l:	move.l	g_DlSlot(a4),a0
	move.l	d0,dl_Bytes(a0)
	move.l	d1,dl_Length(a0)
	move.l	g_DlRec(a4),d0		; (and its record: the bar)
	beq.s	.x
	move.l	d0,a1
	move.l	dl_Bytes(a0),dr_Bytes(a1)
	move.l	d1,dr_Length(a1)
.x:	move.l	g_TkAbort(a4),d0
	rts

; DlProgText - Out: a0 = "Saving NAME: 12 of 40 KB" (or "Saving 2 files:
; ..."), the downloads' progress, in g_StatusBuf
DlProgText:
	movem.l	d2-d5/a2-a3,-(sp)
	moveq	#0,d2			; d2 = how many
	moveq	#0,d3			; d3 = bytes
	moveq	#0,d4			; d4 = of (-1: not known)
	suba.l	a3,a3			; a3 = the one (if one)
	lea	g_Dls(a4),a2
	moveq	#DL_MAX-1,d5
.e:	tst.l	dl_State(a2)
	beq.s	.n
	addq.l	#1,d2
	move.l	a2,a3
	add.l	dl_Bytes(a2),d3
	move.l	dl_Length(a2),d0
	bmi.s	.unk
	tst.l	d4
	bmi.s	.n
	add.l	d0,d4
	bra.s	.n
.unk:	moveq	#-1,d4
.n:	lea	DL_SIZEOF(a2),a2
	dbf	d5,.e
	lea	MsgSaving(pc),a0
	lea	g_StatusBuf(a4),a1
	jsr	StrCopy
	cmp.l	#1,d2
	bne.s	.many
	move.l	a1,a2
	lea	dl_Path(a3),a0		; its name
	move.l	a0,d1
	DOS	FilePart
	move.l	d0,a0
	move.l	a2,a1
	moveq	#60,d0
	jsr	StrCopyN
	bra.s	.num
.many:	move.l	a1,a0
	move.l	d2,d0
	jsr	FmtUDec
	move.l	a0,a1
	lea	MsgFiles(pc),a0
	jsr	StrCopy
.num:	lea	MsgColon(pc),a0
	jsr	StrCopy
	move.l	a1,a0
	move.l	d3,d0
	moveq	#10,d1
	lsr.l	d1,d0
	jsr	FmtUDec
	tst.l	d4
	ble.s	.kb
	move.l	a0,a1
	lea	MsgOf(pc),a0
	jsr	StrCopy
	move.l	a1,a0
	move.l	d4,d0
	moveq	#10,d1
	lsr.l	d1,d0
	jsr	FmtUDec
.kb:	move.l	a0,a1
	lea	MsgKB(pc),a0
	jsr	StrCopy
	lea	g_StatusBuf(a4),a0
	movem.l	(sp)+,d2-d5/a2-a3
	rts

;--------------------------------------------------------------------
; DlStopRec - (dlist.s DlAction: Stop) the download of record a0 stops
; (its file kept: DlEnd, DlCancel); in a slot, or in the tab whose
; loader reads it (no slot was free); the shown tab in G after
;--------------------------------------------------------------------
DlStopRec:
	movem.l	d2-d3/a2,-(sp)
	move.l	a0,d3			; d3 = the record
	lea	g_Dls(a4),a2		; a slot's?
	moveq	#0,d2
.e:	move.l	dl_State(a2),d0
	beq.s	.n
	cmp.l	dl_Rec(a2),d3
	bne.s	.n
	cmp.l	#DL_QUEUED,d0
	bne.s	.run
	bsr	DlCancel		; (not started)
	bra.s	.x
.run:	cmp.l	#DL_RUN,d0
	bne.s	.x			; (ended: freed soon)
	bsr	DlFree			; (its loader ends: DlEnd)
	bra.s	.x
.n:	lea	DL_SIZEOF(a2),a2
	addq.l	#1,d2
	cmp.l	#DL_MAX,d2
	blo.s	.e
	moveq	#0,d2			; a tab's loader reads it?  (Each tab
.t:	cmp.l	g_TabN(a4),d2		;  in G: only the first part of a save
	bhs.s	.x			;  area is as in G)
	move.l	d2,d0
	jsr	TabSelect
	beq.s	.tn
	cmp.l	g_DlRec(a4),d3
	bne.s	.tn
	jsr	NavStop
	bra.s	.x
.tn:	addq.l	#1,d2
	bra.s	.t
.x:	move.l	g_TabFront(a4),d0
	jsr	TabSelect
	movem.l	(sp)+,d2-d3/a2
	rts

;--------------------------------------------------------------------
; DlRestart - (dlist.s DlAction: Restart) the download of record a0
; (stopped, or done) again from its start, into its file, in a slot of
; its own (as an FTP file is fetched again: DlRun); not if no slot is
; free or the file cannot be made (said in the status line).
; DlResume - (Resume) the same, but from where its file ends: the
; rest asked for (Range, If-Range: its validator; FTP: REST); if the
; server sends all of it, the file starts again (DlFromStart).  No
; file (it was deleted): from the start.
;--------------------------------------------------------------------
DlResume:
	moveq	#1,d0
	bra.s	DlFetch
DlRestart:
	moveq	#0,d0
DlFetch:
	movem.l	d2-d3/a2-a3,-(sp)
	move.l	d0,d3			; d3 = 1: resumed
	move.l	a0,a3			; a3 = the record
	cmp.l	#DRS_RUN,dr_State(a3)
	beq	.x
	lea	g_Dls(a4),a2		; a free entry
	moveq	#DL_MAX-1,d0
.f:	tst.l	dl_State(a2)
	beq.s	.free
	lea	DL_SIZEOF(a2),a2
	dbf	d0,.f
	lea	MsgDlBusy(pc),a0
	jsr	GuiStatus
	bra.s	.x
.free:	clr.l	dl_Offset(a2)
	clr.b	dl_IfRange(a2)
	clr.l	dl_Kind(a2)		; (DLK_GET)
	tst.l	d3			; resumed: the file as it is, from its
	beq.s	.new			; end
	lea	dr_Path(a3),a0
	move.l	a0,d1
	move.l	#MODE_OLDFILE,d2
	DOS	Open
	tst.l	d0
	beq.s	.new			; (gone: all of it again)
	move.l	d0,dl_FH(a2)
	move.l	d0,d1
	moveq	#0,d2
	moveq	#OFFSET_END,d3
	DOS	Seek
	move.l	dl_FH(a2),d1		; (Seek says where it was: Seek again)
	moveq	#0,d2
	moveq	#OFFSET_CURRENT,d3
	DOS	Seek
	moveq	#1,d3
	tst.l	d0
	ble.s	.zero
	move.l	d0,dl_Offset(a2)
	lea	dr_ETag(a3),a0		; If-Range: the ETag, else the date
	tst.b	(a0)
	bne.s	.ir
	lea	dr_LastMod(a3),a0
.ir:	lea	dl_IfRange(a2),a1
	move.l	#ETAG_MAX-1,d0
	jsr	StrCopyN
	bra.s	.open
.zero:	moveq	#0,d3			; (empty: from its start)
	bra.s	.open
.new:	moveq	#0,d3
	lea	dr_Path(a3),a0
	move.l	a0,d1
	move.l	#MODE_NEWFILE,d2
	DOS	Open
	tst.l	d0
	bne.s	.fh
	moveq	#ERR_FILE,d0
	move.l	d0,dr_Error(a3)
	bra	.x
.fh:	move.l	d0,dl_FH(a2)
.open:	clr.l	dl_Conn(a2)		; (fetched again: DlRun)
	moveq	#-1,d0
	move.l	d0,dl_Length(a2)
	clr.l	dl_Chunked(a2)
	clr.l	dl_ConnHdr(a2)
	clr.l	dl_Bytes(a2)
	move.l	a3,dl_Rec(a2)
	lea	dr_Path(a3),a0
	lea	dl_Path(a2),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	dr_Url(a3),a0
	lea	dl_Url(a2),a1
	move.l	#URL_MAX-1,d0
	jsr	StrCopyN
	moveq	#DL_QUEUED,d0
	move.l	d0,dl_State(a2)
	addq.l	#1,g_DlCount(a4)
	moveq	#DRS_RUN,d0
	move.l	d0,dr_State(a3)
	move.l	dl_Offset(a2),dr_Bytes(a3)
	clr.l	dr_Error(a3)
	moveq	#-1,d0
	move.l	d0,dr_Length(a3)
	lea	LogRestart(pc),a0	; (for tests: dlrestart / dlresume, the
	tst.l	d3			;  bytes it has)
	beq.s	.lg
	lea	LogResume(pc),a0
.lg:	lea	dr_Path(a3),a1
	move.l	dl_Offset(a2),d0
	jsr	LogEvent
.x:	movem.l	(sp)+,d2-d3/a2-a3
	rts

;--------------------------------------------------------------------
; DlMove - (dlist.s DlAction: Move...) the file of record a0 (not being
; downloaded) where the user says (the ASL requester: its drawer and
; name first): renamed, or (another volume) copied and then deleted,
; in a slot of its own (DlCopy: its bar, Stop)
;--------------------------------------------------------------------
DlMove:
	movem.l	d2-d3/a2-a3,-(sp)
	move.l	a0,a3			; a3 = the record
	cmp.l	#DRS_RUN,dr_State(a3)
	beq	.x
	lea	-512(sp),sp		; the drawer; g_DlPath kept (the shown
	lea	g_DlPath(a4),a0		; tab's loader may use it)
	lea	256(sp),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	dr_Path(a3),a0		; its drawer
	move.l	sp,a1
	move.l	#255,d0
	jsr	StrCopyN
	move.l	sp,d1
	DOS	PathPart
	move.l	d0,a0
	clr.b	(a0)
	lea	dr_Path(a3),a0
	move.l	a0,d1
	DOS	FilePart
	move.l	d0,a1			; its name
	move.l	sp,a0
	lea	MoveTitle(pc),a2
	jsr	AskPathIn
	ble	.back			; (cancelled)
	lea	dr_Path(a3),a0		; the same?
	lea	g_DlPath(a4),a1
.same:	move.b	(a0)+,d0
	cmp.b	(a1)+,d0
	bne.s	.ren
	tst.b	d0
	bne.s	.same
	bra	.back
.ren:	lea	dr_Path(a3),a0		; renamed (the same volume)
	move.l	a0,d1
	lea	g_DlPath(a4),a0
	move.l	a0,d2
	DOS	Rename
	tst.l	d0
	beq.s	.copy
	lea	g_DlPath(a4),a0
	lea	dr_Path(a3),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	LogMoved(pc),a0		; (for tests)
	lea	dr_Path(a3),a1
	moveq	#0,d0
	jsr	LogEvent
	moveq	#1,d0
	move.l	d0,g_DlDirty(a4)
	bra	.back
.copy:	DOS	IoErr			; another volume: copied, in a slot
	cmp.l	#ERROR_RENAME_ACROSS_DEVICES,d0
	bne.s	.err
	lea	g_Dls(a4),a2		; a free entry
	moveq	#DL_MAX-1,d0
.f:	tst.l	dl_State(a2)
	beq.s	.free
	lea	DL_SIZEOF(a2),a2
	dbf	d0,.f
	lea	MsgDlBusy(pc),a0
	jsr	GuiStatus
	bra.s	.back
.err:	lea	MsgNoMove(pc),a0
	jsr	GuiStatus
	bra.s	.back
.free:	moveq	#DLK_MOVE,d0
	move.l	d0,dl_Kind(a2)
	move.l	dr_State(a3),dl_Prev(a2)
	clr.l	dl_Conn(a2)
	clr.l	dl_FH(a2)
	clr.l	dl_Offset(a2)
	move.l	dr_Bytes(a3),dl_Bytes(a2)	; (the record's: back after)
	move.l	dr_Length(a3),dl_Length(a2)
	move.l	a3,dl_Rec(a2)
	lea	dr_Path(a3),a0
	lea	dl_Src(a2),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	g_DlPath(a4),a0
	lea	dl_Path(a2),a1
	move.l	#255,d0
	jsr	StrCopyN
	clr.b	dl_Url(a2)
	moveq	#DL_QUEUED,d0
	move.l	d0,dl_State(a2)
	addq.l	#1,g_DlCount(a4)
	moveq	#DRS_RUN,d0		; its bar, Stop
	move.l	d0,dr_State(a3)
	moveq	#DRF_MOVING,d0
	or.l	d0,dr_Flags(a3)
	clr.l	dr_Bytes(a3)
	moveq	#1,d0
	move.l	d0,g_DlDirty(a4)
.back:	lea	256(sp),a0		; g_DlPath as it was
	lea	g_DlPath(a4),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	512(sp),sp
.x:	movem.l	(sp)+,d2-d3/a2-a3
	rts

;--------------------------------------------------------------------
; DlCopy - (DlRun: DLK_MOVE, entry a2) its file copied to the other
; volume (dl_Src to dl_Path) in pieces, yielding between them; then the
; original deleted and the record's file the new one.  Stopped or
; failed: the copy deleted, the record as it was.
;--------------------------------------------------------------------
COPY_PIECE	equ	16384
DlCopy:
	movem.l	d2-d7/a3,-(sp)
	move.l	dl_Rec(a2),a3		; a3 = the record
	moveq	#0,d6			; d6 = 1: copied
	moveq	#0,d4			; d4 = the original
	moveq	#0,d5			; d5 = the copy
	move.l	#COPY_PIECE,d0
	jsr	Alloc
	move.l	d0,d7			; d7 = the piece's buffer
	beq	.end
	lea	dl_Src(a2),a0
	move.l	a0,d1
	move.l	#MODE_OLDFILE,d2
	DOS	Open
	move.l	d0,d4
	beq	.end
	move.l	d4,d1			; its size: the bar's
	moveq	#0,d2
	moveq	#OFFSET_END,d3
	DOS	Seek
	move.l	d4,d1
	moveq	#0,d2
	moveq	#OFFSET_BEGINNING,d3
	DOS	Seek
	move.l	d0,dr_Length(a3)
	lea	dl_Path(a2),a0
	move.l	a0,d1
	move.l	#MODE_NEWFILE,d2
	DOS	Open
	move.l	d0,d5
	beq.s	.end
.l:	move.l	d4,d1
	move.l	d7,d2
	move.l	#COPY_PIECE,d3
	DOS	Read
	tst.l	d0
	bmi.s	.end			; (an error)
	beq.s	.all
	move.l	d0,d3
	move.l	d5,d1
	move.l	d7,d2
	DOS	Write
	cmp.l	d3,d0
	bne.s	.end
	add.l	d3,dr_Bytes(a3)
	jsr	TaskPoll		; (the window first; stopped?)
	beq.s	.l
	bra.s	.end
.all:	moveq	#1,d6
.end:	move.l	d5,d1			; closed
	beq.s	.c1
	DOS	Close
.c1:	move.l	d4,d1
	beq.s	.c2
	DOS	Close
.c2:	move.l	d7,a1
	jsr	Free
	bsr.s	MoveBack		; the record as it was, or with
	tst.l	d6			; its new file
	beq.s	.del
	lea	dl_Src(a2),a0		; copied: the original deleted, the
	move.l	a0,d1			; record's file the new one
	DOS	DeleteFile
	lea	dl_Path(a2),a0
	lea	dr_Path(a3),a1
	move.l	#255,d0
	jsr	StrCopyN
	lea	LogMoved(pc),a0		; (for tests)
	lea	dr_Path(a3),a1
	moveq	#1,d0
	jsr	LogEvent
	bra.s	.d
.del:	lea	dl_Path(a2),a0		; not: the copy deleted
	move.l	a0,d1
	DOS	DeleteFile
	lea	MsgNoMove(pc),a0
	lea	g_DlMsg(a4),a1
	jsr	StrCopy
	moveq	#1,d0
	move.l	d0,g_DlMsgNew(a4)
.d:	moveq	#1,d0
	move.l	d0,g_DlDirty(a4)
	movem.l	(sp)+,d2-d7/a3
	rts

; MoveBack - (a move of entry a2 ends) its record as it was before:
; state, bytes, length, not moving
MoveBack:
	move.l	dl_Rec(a2),a0
	moveq	#~DRF_MOVING,d0
	and.l	d0,dr_Flags(a0)
	move.l	dl_Prev(a2),dr_State(a0)
	move.l	dl_Bytes(a2),dr_Bytes(a0)
	move.l	dl_Length(a2),dr_Length(a0)
	rts

;--------------------------------------------------------------------
; DlFromStart - (http.s: a download resumed, but the server sends all
; of it: 200) its file emptied, from its start
;--------------------------------------------------------------------
DlFromStart:
	movem.l	d2-d3,-(sp)
	move.l	g_DlFH(a4),d1
	ble.s	.x
	moveq	#0,d2
	moveq	#OFFSET_BEGINNING,d3
	DOS	SetFileSize
	move.l	g_DlFH(a4),d1
	moveq	#0,d2
	moveq	#OFFSET_BEGINNING,d3
	DOS	Seek
	clr.l	g_DlOffset(a4)
	lea	LogFromStart(pc),a0	; (for tests)
	lea	g_DlPath(a4),a1
	moveq	#0,d0
	jsr	LogEvent
.x:	movem.l	(sp)+,d2-d3
	rts

;--------------------------------------------------------------------
; DlStopAll - (event loop: the menu, Ctrl-C, quitting) the downloads
; stop, their files deleted; the shown tab in G after
;--------------------------------------------------------------------
DlStopAll:
	movem.l	d2/a2,-(sp)
	tst.l	g_DlCount(a4)
	beq.s	.none
	lea	g_Dls(a4),a2
	moveq	#0,d2
.e:	move.l	dl_State(a2),d0
	beq.s	.n
	cmp.l	#DL_QUEUED,d0
	bne.s	.run
	bsr	DlCancel
	bra.s	.n
.run:	bsr	DlFree			; (its loader ends: DlEnd says so)
.n:	lea	DL_SIZEOF(a2),a2
	addq.l	#1,d2
	cmp.l	#DL_MAX,d2
	blo.s	.e
	move.l	g_TabFront(a4),d0
	jsr	TabSelect
	tst.l	g_Quit(a4)
	bne.s	.x
	tst.l	g_DlMsgNew(a4)
	beq.s	.x
	clr.l	g_DlMsgNew(a4)
	lea	g_DlMsg(a4),a0
	jsr	GuiStatus
	bra.s	.x
.none:	tst.l	g_Quit(a4)
	bne.s	.x
	lea	MsgNoDl(pc),a0
	jsr	GuiStatus
.x:	movem.l	(sp)+,d2/a2
	rts

;--------------------------------------------------------------------
; DlQuitOk - (quitting) downloads still going: quit all the same?  The
; user is asked (not when ARexx said QUIT: g_Quit 2)
; Out: d0 = 1 to quit (CCR set)
;--------------------------------------------------------------------
DlQuitOk:
	tst.l	g_DlCount(a4)
	beq.s	.yes
	cmp.l	#2,g_Quit(a4)
	beq.s	.yes
	movem.l	a2-a3,-(sp)
	lea	LogAskQuit(pc),a0	; (for tests)
	suba.l	a1,a1
	move.l	g_DlCount(a4),d0
	jsr	LogEvent
	move.l	g_Window(a4),a0
	lea	QuitEasy(pc),a1
	suba.l	a2,a2
	suba.l	a3,a3
	INTUI	EasyRequestArgs
	movem.l	(sp)+,a2-a3
	tst.l	d0
	rts
.yes:	moveq	#1,d0
	rts

QuitEasy:
	dc.l	EasyStruct_SIZEOF,0,QuitTitle,QuitText,QuitGads
QuitTitle:	dc.b	"Velox",0
QuitText:	dc.b	"Files are still being downloaded.",10
		dc.b	"Quitting stops them; the Downloads",10
		dc.b	"tab keeps what has come so far.",0
QuitGads:	dc.b	"Quit|Cancel",0
MsgSaving:	dc.b	"Saving ",0
MsgFiles:	dc.b	" files",0
MsgColon:	dc.b	": ",0
MsgOf:		dc.b	" of ",0
MsgKB:		dc.b	" KB",0
MsgNoDl:	dc.b	"No downloads",0
MsgDlMem:	dc.b	"Download failed: out of memory",0
MsgDlBusy:	dc.b	"Too many downloads at once: Restart one later",0
LogRestart:	dc.b	"dlrestart",0
LogResume:	dc.b	"dlresume",0
LogFromStart:	dc.b	"dlfromstart",0
LogMoved:	dc.b	"dlmoved",0
MoveTitle:	dc.b	"Move the file to",0
MsgNoMove:	dc.b	"The file could not be moved",0
LogBg:		dc.b	"dlbg",0
LogProg:	dc.b	"dlprog",0
LogDlStop:	dc.b	"dlstopped",0
LogAskQuit:	dc.b	"quitask",0
	even
