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

	xdef	DlDetach,DlWork,DlStopAll,DlQuitOk
	xref	TabSlot,TabDrop,TabSelect,TabBase,TaskStart,TaskNow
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
	rts
.go:	movem.l	d2-d3/a2,-(sp)
	moveq	#0,d3			; d3 = 1: G changed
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
	clr.l	dl_State(a2)
	subq.l	#1,g_DlCount(a4)
.x:	rts

; DlCancel - entry a2, never started, goes: its connection closed, its
; file deleted
DlCancel:
	move.l	dl_Conn(a2),a0
	clr.l	dl_Conn(a2)
	jsr	ConnClose
	move.l	dl_FH(a2),d1
	clr.l	dl_FH(a2)
	DOS	Close
	lea	dl_Path(a2),a0
	move.l	a0,d1
	DOS	DeleteFile
	lea	LogDlStop(pc),a0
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
	move.l	g_DlSlot(a4),a0
	move.l	d0,dl_Bytes(a0)
	move.l	d1,dl_Length(a0)
	move.l	g_TkAbort(a4),d0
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
		dc.b	"Quitting stops them, and deletes",10
		dc.b	"what has come so far.",0
QuitGads:	dc.b	"Quit|Cancel",0
MsgSaving:	dc.b	"Saving ",0
MsgFiles:	dc.b	" files",0
MsgColon:	dc.b	": ",0
MsgOf:		dc.b	" of ",0
MsgKB:		dc.b	" KB",0
MsgNoDl:	dc.b	"No downloads",0
MsgDlMem:	dc.b	"Download failed: out of memory",0
LogBg:		dc.b	"dlbg",0
LogProg:	dc.b	"dlprog",0
LogDlStop:	dc.b	"dlstopped",0
LogAskQuit:	dc.b	"quitask",0
	even
