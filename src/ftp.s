;
; ftp.s - ftp:// pages through vecto.library, the FTP engine of
;         Vecto (an FTP client in 68k assembly, also on Aminet)
;
; FtpGet answers for HttpGet: a file comes into g_Resp as the body of
; a response (its type from its name), a directory as a generated page
; listing it, and a path naming a directory without its / as a
; redirect to it with one (as web servers do).  One session is kept
; and used again for the next page of the same server, as HTTP
; keep-alive does; a server that has closed it meanwhile gets a new
; one.  The session is Velox's (made with g_SocketBase), and its waits
; go through WaitSocket, so the window is served and Stop works.  The
; loaders of two tabs take turns with it (g_FtpLock).
;
; vecto.library is opened when an ftp:// address is first used; Velox
; works without it (ftp:// pages then say where to get it).
;

	include	"velox.i"
	include	"vecto.i"

	xdef	FtpGet,FtpExit
	xref	G,NetOpen,WaitSocket,GuiProgress,TaskWaitLock,LogEvent
	xref	BufClear,BufAppend,BufAppendStr,BufAppendByte
	xref	StrCopy,StrCopyN,StrIPrefix,FmtDec,DlWrite,DlDetach

VX	MACRO
	move.l	g_VxBase(a4),a6
	jsr	_LVO\1(a6)
	ENDM

NAME_W	equ	38			; a listing: the names' column

	section	code,code

;--------------------------------------------------------------------
; FtpGet - fetch an ftp:// URL into g_Resp (HttpGet's part)
; In:  g_Resp+r_Url = the URL
; Out: d0 = 200 (a file, a listing), 301 (r_Location: the directory
;      with its /), or 0 (g_Error; ERR_FTP: the reason in g_FtpMsg)
;--------------------------------------------------------------------
FtpGet:
	movem.l	d2-d3/a2-a3/a5,-(sp)
	lea	g_Resp(a4),a3
	tst.l	g_TkIn(a4)		; (a tab's loader: one at a time)
	beq.s	.lock
	lea	g_FtpLock(a4),a0
	jsr	TaskWaitLock
	bne.s	.lock
	SETERR	ERR_ABORT
	moveq	#0,d0
	bra	.x
.lock:	moveq	#1,d0
	move.l	d0,g_FtpLock(a4)
	clr.l	r_Status(a3)		; an empty response
	moveq	#-1,d0
	move.l	d0,r_Length(a3)
	move.l	d0,r_MaxAge(a3)
	move.l	d0,r_Expires(a3)
	clr.l	r_Chunked(a3)
	clr.l	r_Reuse(a3)
	clr.l	r_ConnHdr(a3)
	moveq	#1,d0
	move.l	d0,r_NoStore(a3)	; (not cached: listings change)
	clr.l	r_Date(a3)
	clr.b	r_CType(a3)
	clr.b	r_Location(a3)
	clr.b	r_Refresh(a3)
	clr.b	r_ETag(a3)
	clr.b	r_LastMod(a3)
	lea	r_Body(a3),a0
	jsr	BufClear
	bsr	OpenSession		; vecto.library, a session (kept)
	beq	.fail
	lea	r_Url(a3),a0
	lea	fm_Url(a5),a1
	VX	VxParseUrl
	tst.l	d0
	bne.s	.url
	SETERR	ERR_URL
	bra	.fail
.url:	moveq	#1,d2			; a kept connection may have ended:
.try:	bsr	Login			; then once more, on a new one
	beq	.err
	tst.l	fm_Url+vxu_Dir(a5)
	bne.s	.dir
	bsr	FetchFile
	bne.s	.ok
	bsr	IsDir			; refused: a directory without its /?
	bne.s	.redir
	bra.s	.again
.dir:	bsr	Listing
	bne.s	.ok
.again:	tst.l	g_DlFH(a4)		; (a download begun: not again)
	bmi.s	.drop
	bne.s	.err
	move.l	g_FtpSess(a4),a0
	tst.l	vxs_Connected(a0)
	bne.s	.err
	cmp.l	#VXERR_ABORT,vxs_Error(a0)
	beq.s	.err
	tst.l	g_TkAbort(a4)
	bne.s	.err
	lea	r_Body(a3),a0
	jsr	BufClear
	dbf	d2,.try
.err:	bsr	FtpError
	bra.s	.fail
.drop:	move.l	g_FtpSess(a4),a0	; stopped by DataHook (not wanted, or
	VX	VxQuit			; fetched in the background): after
	bra.s	.err			; an ABOR as the file ended, the
					; replies would be one behind
.redir:	lea	r_Url(a3),a0		; Location: the URL and a /
	lea	r_Location(a3),a1
	move.l	#URL_MAX-2,d0
	jsr	StrCopyN
	move.b	#'/',(a1)+
	clr.b	(a1)
	move.l	#301,d0
	bra.s	.st
.ok:	move.l	#200,d0
.st:	move.l	d0,r_Status(a3)
	move.l	r_Body+buf_Len(a3),r_Length(a3)
	bra.s	.un
.fail:	moveq	#0,d0
.un:	clr.l	g_FtpLock(a4)
.x:	movem.l	(sp)+,d2-d3/a2-a3/a5
	tst.l	d0
	rts

;--------------------------------------------------------------------
; OpenSession - vecto.library open, the session made (once)
; Out: d0 = 0 if not (g_Error)
;--------------------------------------------------------------------
;      a5 = g_FtpMem (the buffers)
OpenSession:
	move.l	a2,-(sp)
	move.l	g_FtpMem(a4),d0		; the buffers (once)
	bne.s	.mem
	move.l	#FM_SIZEOF,d0
	move.l	#MEMF_ANY!MEMF_CLEAR,d1
	EXEC	AllocVec
	move.l	d0,g_FtpMem(a4)
	beq.s	.nomem
.mem:	move.l	d0,a5
	tst.l	g_FtpSess(a4)
	bne.s	.ok
	jsr	NetOpen			; (Velox's socket library)
	beq.s	.x
	tst.l	g_VxBase(a4)
	bne.s	.lib
	lea	LibNames(pc),a2
.l:	move.l	a2,a1
	moveq	#VECTO_VERSION,d0
	EXEC	OpenLibrary
	move.l	d0,g_VxBase(a4)
	bne.s	.lib
.n:	tst.b	(a2)+
	bne.s	.n
	tst.b	(a2)
	bne.s	.l
	lea	MsgNoLib(pc),a0
	bsr	SetMsg
	bra.s	.no
.lib:	move.l	g_SocketBase(a4),d0
	VX	VxNewSession
	move.l	d0,g_FtpSess(a4)
	beq.s	.nomem
	move.l	d0,a0
	lea	WaitHook(pc),a1
	move.l	a1,vxs_WaitHook(a0)
	lea	ProgHook(pc),a1
	move.l	a1,vxs_ProgressHook(a0)
	move.l	#NET_TIMEOUT,vxs_Timeout(a0)
.ok:	moveq	#1,d0
.x:	move.l	(sp)+,a2
	rts
.nomem:	SETERR	ERR_NOMEM
.no:	moveq	#0,d0
	bra.s	.x

LibNames:	VECTONAME
		dc.b	"PROGDIR:Libs/vecto.library",0
		dc.b	"PROGDIR:vecto.library",0
		dc.b	0
MsgNoLib:	dc.b	"ftp:// addresses need vecto.library, which comes "
		dc.b	"with Vecto, the FTP client (Aminet: comm/tcp/vecto)",0
	even

; WaitHook - the session's waits: Velox's (the loader yields, the
; window is served).  In: d0 = socket, d1 = direction.  Out: d0
WaitHook:
	movem.l	a2/a4,-(sp)
	move.l	a0,a2
	lea	G,a4
	jsr	WaitSocket
	tst.l	d0
	bne.s	.x
	cmp.l	#ERR_TIMEOUT,g_Error(a4)	; (else: stopped)
	bne.s	.x
	move.l	#VXERR_TIMEOUT,vxs_Error(a2)
.x:	movem.l	(sp)+,a2/a4
	tst.l	d0
	rts

; ProgHook - a transfer's progress, in the status line
ProgHook:
	move.l	a4,-(sp)
	lea	G,a4
	move.l	vxs_Bytes(a0),d0
	move.l	vxs_Total(a0),d1
	move.l	g_DlSlot(a4),a0		; a download in the background:
	tst.l	g_DlSlot(a4)		; its entry (dl.s)
	bne.s	.dl
	tst.l	g_ProgressHook(a4)	; (a page load shows it)
	beq.s	.x
	jsr	GuiProgress
.x:	move.l	(sp)+,a4
	rts
.dl:	move.l	d0,dl_Bytes(a0)
	move.l	d1,dl_Length(a0)
	bra.s	.x

;--------------------------------------------------------------------
; (these use a5 = g_FtpMem)

; Login - the session connected and logged in as g_FtpUrl wants; a
; connection to the same server as the same user is used again
; Out: d0 = 0 if not (the session's vxs_Error)
;--------------------------------------------------------------------
Login:	movem.l	a2-a3,-(sp)
	lea	fm_Tmp(a5),a1		; "user:password@host:port"
	lea	fm_Url+vxu_User(a5),a0
	bsr	Cat
	move.b	#':',(a1)+
	lea	fm_Url+vxu_Pass(a5),a0
	bsr	Cat
	move.b	#'@',(a1)+
	lea	fm_Url+vxu_Host(a5),a0
	bsr	Cat
	move.b	#':',(a1)+
	move.l	a1,a0
	move.l	fm_Url+vxu_Port(a5),d0
	jsr	FmtDec
	move.l	g_FtpSess(a4),a3
	tst.l	vxs_Connected(a3)	; the same as the kept one?
	beq.s	.new
	lea	fm_Tmp(a5),a0
	lea	fm_Who(a5),a1
.c:	move.b	(a0)+,d0
	cmp.b	(a1)+,d0
	bne.s	.new
	tst.b	d0
	bne.s	.c
	moveq	#1,d0
	bra.s	.x
.new:	lea	fm_Tmp(a5),a0
	lea	fm_Who(a5),a1
	move.l	#WHO_MAX-1,d0
	jsr	StrCopyN
	move.l	a3,a0
	lea	fm_Url+vxu_Host(a5),a1
	move.l	fm_Url+vxu_Port(a5),d0
	VX	VxConnect
	tst.l	d0
	beq.s	.x
	move.l	a3,a0
	lea	fm_Url+vxu_User(a5),a1
	lea	fm_Url+vxu_Pass(a5),a2
	VX	VxLogin
	tst.l	d0
	beq.s	.x
	move.l	a3,a0			; the login directory (vxs_Pwd), for
	VX	VxPwd			; going back after IsDir
	moveq	#1,d0
.x:	movem.l	(sp)+,a2-a3
	rts

; Cat - a0 after a1 (a1 at the end, NUL written)
Cat:	move.b	(a0)+,(a1)+
	bne.s	Cat
	subq.l	#1,a1
	rts

; IsDir - after a refused fetch: is the path a directory?  Then it is
; left again (to the login directory).  Out: d0 = 1 if so
IsDir:	move.l	g_FtpSess(a4),a0
	cmp.l	#VXERR_REFUSED,vxs_Error(a0)
	bne.s	.no
	move.l	vxs_Error(a0),-(sp)	; (the fetch's reply: kept for the
	lea	vxs_Reply(a0),a0		;  error page)
	lea	fm_Msg(a5),a1
	jsr	StrCopy
	lea	CCwd(pc),a0
	lea	fm_Url+vxu_Path(a5),a1
	bsr	Cmd
	cmp.l	#250,d0
	bne.s	.not
	move.l	g_FtpSess(a4),a0	; back
	lea	vxs_Pwd(a0),a1
	lea	CCwd(pc),a0
	bsr	Cmd
	addq.l	#4,sp
	moveq	#1,d0
	rts
.not:	move.l	g_FtpSess(a4),a1	; (the fetch's error again)
	move.l	(sp)+,vxs_Error(a1)
	lea	vxs_Reply(a1),a1
	lea	fm_Msg(a5),a0
	jsr	StrCopy
.no:	moveq	#0,d0
	rts

; Cmd - "<a0><a1>" to the server.  Out: d0 = the reply's code
Cmd:	move.l	a1,-(sp)
	lea	fm_Tmp(a5),a1
	jsr	StrCopy
	move.l	(sp)+,a0
	jsr	StrCopy
	move.l	g_FtpSess(a4),a0
	lea	fm_Tmp(a5),a1
	VX	VxCommand
	rts

CCwd:	dc.b	"CWD ",0
	even

;--------------------------------------------------------------------
; FetchFile - the file of g_FtpUrl into r_Body, its type from its name
; Out: d0 = 0 if it failed
;--------------------------------------------------------------------
FetchFile:
	move.l	a2,-(sp)
	bsr	TypeOf
	clr.l	g_DlAsked(a4)		; (NavHead: when its data comes)
	move.l	g_FtpSess(a4),a0
	lea	fm_Url+vxu_Path(a5),a1
	moveq	#0,d0
	lea	DataHook(pc),a2
	VX	VxRetr
	move.l	(sp)+,a2
	tst.l	d0
	rts

; DataHook - a file's data (a1, d0 bytes) into r_Body, or (a download:
; g_HeadHook asked when the first came) into its file.
; Out: d0 = 0 stop
DataHook:
	movem.l	d2-d3/a2/a4/a6,-(sp)
	lea	G,a4
	move.l	a1,a2
	move.l	d0,d2
	tst.l	g_DlAsked(a4)		; the first data: the file is there,
	bne.s	.go			; a page or a download?
	moveq	#1,d0
	move.l	d0,g_DlAsked(a4)
	move.l	g_HeadHook(a4),d0
	beq.s	.go
	tst.l	g_DlFH(a4)
	bne.s	.go
	move.l	#200,g_Resp+r_Status(a4)	; (as an HTTP response's)
	move.l	d0,a0
	jsr	(a0)
	clr.l	g_Resp+r_Status(a4)
	tst.l	d0
	beq.s	.go
	move.l	d0,g_DlFH(a4)		; (-1: not wanted)
	clr.l	g_DlBytes(a4)
	tst.l	d0
	bmi.s	.stop
	suba.l	a0,a0			; a download: fetched again in the
	jsr	DlDetach		; background if it can (this one
	beq.s	.go			; stops), else here
	moveq	#-1,d0
	move.l	d0,g_DlFH(a4)
	bra.s	.stop
.go:	move.l	a2,a1
	move.l	d2,d0
	tst.l	g_DlFH(a4)
	bne.s	.file
	lea	g_Resp+r_Body(a4),a0
	jsr	BufAppend
	bra.s	.x
.file:	move.l	a1,a0
	jsr	DlWrite
	bne.s	.ok
.stop:	moveq	#0,d0
	bra.s	.x
.ok:	moveq	#1,d0
.x:	movem.l	(sp)+,d2-d3/a2/a4/a6
	tst.l	d0
	rts

; TypeOf - r_CType from the name in g_FtpUrl: HTML, text (also README,
; .readme, sources), pictures; else a file to save
TypeOf:	movem.l	a2,-(sp)
	lea	fm_Url+vxu_Path(a5),a0	; the name
	move.l	a0,a2
.l:	move.b	(a0)+,d0
	beq.s	.e
	cmp.b	#'/',d0
	bne.s	.l
	move.l	a0,a2
	bra.s	.l
.e:	move.l	a2,a0			; README, INSTALL ... : text
	lea	TextNames(pc),a1
	bsr	Prefix
	bne.s	.text
	move.l	a2,a0			; the extension
	moveq	#0,d1
.x1:	move.b	(a0)+,d0
	beq.s	.x2
	cmp.b	#'.',d0
	bne.s	.x1
	move.l	a0,d1
	bra.s	.x1
.x2:	tst.l	d1
	beq.s	.bin
	move.l	d1,a2
	lea	Types(pc),a1		; extension: type
.t:	tst.b	(a1)
	beq.s	.bin
	move.l	a2,a0
	movem.l	a1,-(sp)
	bsr	Same
	movem.l	(sp)+,a1
	bne.s	.hit
.s1:	tst.b	(a1)+			; past the extension and its type
	bne.s	.s1
.s2:	tst.b	(a1)+
	bne.s	.s2
	bra.s	.t
.hit:	tst.b	(a1)+
	bne.s	.hit
	move.l	a1,a0
	bra.s	.set
.text:	lea	CtText(pc),a0
	bra.s	.set
.bin:	lea	CtBin(pc),a0
.set:	lea	g_Resp+r_CType(a4),a1
	moveq	#63,d0
	jsr	StrCopyN
	movem.l	(sp)+,a2
	rts

; Prefix - is a0 one of the words at a1 (ignoring case)?
; Out: d0 = 1 if so
Prefix:	movem.l	a2-a3,-(sp)
	move.l	a0,a3
	move.l	a1,a2
.w:	tst.b	(a2)
	beq.s	.no
	move.l	a3,a0
	move.l	a2,a1
	bsr.s	Same
	bne.s	.yes
.n:	tst.b	(a2)+
	bne.s	.n
	bra.s	.w
.yes:	moveq	#1,d0
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,a2-a3
	rts

; Same - is a0 the word a1 (ignoring case)?  Out: d0 = 1 if so
Same:	move.l	a0,-(sp)
	jsr	StrIPrefix
	move.l	(sp)+,a1
	beq.s	.x
	moveq	#0,d0
	tst.b	(a0)
	seq	d0
	and.l	#1,d0
.x:	rts

TextNames:	dc.b	"readme",0,"install",0,"copying",0,"license",0
		dc.b	"changelog",0,"changes",0,"news",0,"todo",0,"authors",0,0
Types:		dc.b	"html",0,"text/html",0
		dc.b	"htm",0,"text/html",0
		dc.b	"shtml",0,"text/html",0
		dc.b	"txt",0,"text/plain",0
		dc.b	"readme",0,"text/plain",0
		dc.b	"doc",0,"text/plain",0
		dc.b	"guide",0,"text/plain",0
		dc.b	"diz",0,"text/plain",0
		dc.b	"nfo",0,"text/plain",0
		dc.b	"md",0,"text/plain",0
		dc.b	"c",0,"text/plain",0
		dc.b	"h",0,"text/plain",0
		dc.b	"s",0,"text/plain",0
		dc.b	"i",0,"text/plain",0
		dc.b	"asm",0,"text/plain",0
		dc.b	"rexx",0,"text/plain",0
		dc.b	"py",0,"text/plain",0
		dc.b	"css",0,"text/css",0
		dc.b	"png",0,"image/png",0
		dc.b	"jpg",0,"image/jpeg",0
		dc.b	"jpeg",0,"image/jpeg",0
		dc.b	"gif",0,"image/gif",0
		dc.b	"webp",0,"image/webp",0
		dc.b	"svg",0,"image/svg+xml",0
		dc.b	0
CtText:		dc.b	"text/plain",0
CtBin:		dc.b	"application/octet-stream",0
CtHtml:		dc.b	"text/html; charset=iso-8859-1",0
	even

;--------------------------------------------------------------------
; Listing - the directory of g_FtpUrl as a page in r_Body
; Out: d0 = 0 if it failed
;--------------------------------------------------------------------
Listing:
	movem.l	a2,-(sp)
	lea	CtHtml(pc),a0
	lea	g_Resp+r_CType(a4),a1
	jsr	StrCopy
	clr.l	g_FtpCount(a4)
	lea	PgHead(pc),a1		; "<title>/pub/ on host</title>"
	bsr	Put
	lea	fm_Url+vxu_Path(a5),a1
	bsr	PathOut
	lea	PgOn(pc),a1
	bsr	Put
	lea	fm_Url+vxu_Host(a5),a1
	bsr	PutEsc
	lea	PgH1(pc),a1
	bsr	Put
	lea	fm_Url+vxu_Path(a5),a1
	bsr	PathOut
	lea	PgOn(pc),a1
	bsr	Put
	lea	fm_Url+vxu_Host(a5),a1
	bsr	PutEsc
	lea	PgPre(pc),a1
	bsr	Put
	tst.b	fm_Url+vxu_Path(a5)	; up (not from the login directory)
	beq.s	.list
	lea	PgUp(pc),a1
	bsr	Put
.list:	move.l	g_FtpSess(a4),a0
	lea	fm_Url+vxu_Path(a5),a1
	tst.b	(a1)
	bne.s	.p
	suba.l	a1,a1
.p:	moveq	#VXL_ENTRIES,d0
	lea	EntryHook(pc),a2
	VX	VxList
	tst.l	d0
	beq.s	.x
	lea	PgEnd(pc),a1		; "</pre><p>12 entries</p>"
	bsr	Put
	lea	-16(sp),sp
	move.l	sp,a0
	move.l	g_FtpCount(a4),d0
	jsr	FmtDec
	move.l	sp,a1
	bsr	Put
	lea	16(sp),sp
	lea	PgEnd2(pc),a1
	bsr	Put
	moveq	#1,d0
.x:	movem.l	(sp)+,a2
	rts

PgHead:	dc.b	"<html><head><title>",0
PgOn:	dc.b	" on ",0
PgH1:	dc.b	"</title></head><body><h2>",0
PgPre:	dc.b	"</h2><pre>",0
PgUp:	dc.b	'<a href="../">Up one level</a>',10,10,0
PgEnd:	dc.b	"</pre><p>",0
PgEnd2:	dc.b	" entries</p></body></html>",10,0
	even

; PathOut - "/" and the path a1 (escaped)
PathOut:
	move.l	a1,-(sp)
	moveq	#'/',d0
	bsr	PutByte
	move.l	(sp)+,a1
	bra	PutEsc

; EntryHook - VxList's hook: a line of the listing for VxEntry a1
; '<a href="name/">name/</a>     12 KB  28-Nov-26 22:19'
EntryHook:
	movem.l	d2/a2/a4,-(sp)
	lea	G,a4
	move.l	a1,a2
	addq.l	#1,g_FtpCount(a4)
	lea	PgA(pc),a1
	bsr	Put
	move.l	vxe_Name(a2),a1		; the address: escaped
	bsr	PutHref
	cmp.l	#VXE_DIR,vxe_Type(a2)
	bne.s	.f
	moveq	#'/',d0
	bsr	PutByte
.f:	lea	PgA2(pc),a1
	bsr	Put
	move.l	vxe_Name(a2),a1		; the name shown
	bsr	PutEsc
	move.l	vxe_Name(a2),a0		; its width
	moveq	#-1,d2
.w:	addq.l	#1,d2
	tst.b	(a0)+
	bne.s	.w
	cmp.l	#VXE_DIR,vxe_Type(a2)
	bne.s	.f2
	moveq	#'/',d0
	bsr	PutByte
	addq.l	#1,d2
.f2:	lea	PgA3(pc),a1
	bsr	Put
	sub.l	#NAME_W,d2		; the columns
	neg.l	d2
	bgt.s	.pad
	moveq	#1,d2
.pad:	moveq	#' ',d0
	bsr	PutByte
	subq.l	#1,d2
	bgt.s	.pad
	lea	-32(sp),sp		; the size (files), right-aligned
	move.l	sp,a0
	clr.b	(a0)
	cmp.l	#VXE_DIR,vxe_Type(a2)
	beq.s	.sz
	move.l	vxe_Size(a2),d0
	bsr	FmtSize
.sz:	move.l	sp,a0
	moveq	#-1,d2
.sl:	addq.l	#1,d2
	tst.b	(a0)+
	bne.s	.sl
	sub.l	#9,d2
	neg.l	d2
.sp:	subq.l	#1,d2
	bmi.s	.so
	moveq	#' ',d0
	bsr	PutByte
	bra.s	.sp
.so:	move.l	sp,a1
	bsr	Put
	move.l	vxe_Date(a2),d0		; the date
	beq.s	.nd
	moveq	#' ',d0
	bsr	PutByte
	moveq	#' ',d0
	bsr	PutByte
	move.l	vxe_Date(a2),d0
	move.l	sp,a0
	bsr	FmtDate
	move.l	sp,a1
	bsr	Put
.nd:	lea	32(sp),sp
	moveq	#10,d0
	bsr	PutByte
	movem.l	(sp)+,d2/a2/a4
	rts

PgA:	dc.b	'<a href="',0
PgA2:	dc.b	'">',0
PgA3:	dc.b	"</a>",0
	even

;--------------------------------------------------------------------
; Into r_Body (Out: d0 = 0 when out of memory)
;--------------------------------------------------------------------
; Put - a1 = string
Put:	lea	g_Resp+r_Body(a4),a0
	jmp	BufAppendStr
; PutByte - d0
PutByte:
	lea	g_Resp+r_Body(a4),a0
	jmp	BufAppendByte

; PutEsc - a1 = text, with < & " escaped
PutEsc:	move.l	a2,-(sp)
	move.l	a1,a2
.l:	moveq	#0,d0
	move.b	(a2)+,d0
	beq.s	.x
	lea	EscLt(pc),a1
	cmp.b	#'<',d0
	beq.s	.e
	lea	EscAmp(pc),a1
	cmp.b	#'&',d0
	beq.s	.e
	lea	EscQuot(pc),a1
	cmp.b	#'"',d0
	beq.s	.e
	bsr.s	PutByte
	bra.s	.l
.e:	bsr.s	Put
	bra.s	.l
.x:	move.l	(sp)+,a2
	rts

EscLt:		dc.b	"&lt;",0
EscAmp:		dc.b	"&amp;",0
EscQuot:	dc.b	"&quot;",0
	even

; PutHref - a1 = a name, for an address: all but letters, digits and
; -._~ as %XX
PutHref:
	movem.l	d2/a2,-(sp)
	move.l	a1,a2
.l:	moveq	#0,d2
	move.b	(a2)+,d2
	beq.s	.x
	move.l	d2,d0
	or.b	#$20,d0
	cmp.b	#'a',d0
	blo.s	.nl
	cmp.b	#'z',d0
	bls.s	.as
.nl:	cmp.b	#'0',d2
	blo.s	.sym
	cmp.b	#'9',d2
	bls.s	.as
.sym:	lea	Safe(pc),a0
.s:	move.b	(a0)+,d0
	beq.s	.pct
	cmp.b	d0,d2
	beq.s	.as
	bra.s	.s
.as:	move.l	d2,d0
	bsr	PutByte
	bra.s	.l
.pct:	moveq	#'%',d0
	bsr	PutByte
	move.l	d2,d0
	lsr.b	#4,d0
	move.b	Hex(pc,d0.w),d0
	bsr	PutByte
	moveq	#15,d0
	and.l	d2,d0
	move.b	Hex(pc,d0.w),d0
	bsr	PutByte
	bra.s	.l
.x:	movem.l	(sp)+,d2/a2
	rts

Hex:	dc.b	"0123456789ABCDEF"
Safe:	dc.b	"-._~",0
	even

;--------------------------------------------------------------------
; FmtSize - d0 bytes as "999 B", "12.3 KB", "4.5 MB" at a0 (after
; Vecto's out.s).  Out: a0 at the NUL
;--------------------------------------------------------------------
FmtSize:
	move.l	d2,-(sp)
	lea	Units(pc),a1
	moveq	#0,d2
	cmp.l	#1024,d0
	blo.s	.int
.u:	addq.l	#3,a1
	move.l	d0,d2
	and.l	#1023,d2
	mulu.w	#10,d2
	lsr.l	#8,d2
	lsr.l	#2,d2
	moveq	#10,d1
	lsr.l	d1,d0
	cmp.l	#1024,d0
	bhs.s	.u
	cmp.l	#100,d0
	bhs.s	.int
	move.l	a1,-(sp)
	jsr	FmtDec
	move.b	#'.',(a0)+
	move.l	d2,d0
	jsr	FmtDec
	move.l	(sp)+,a1
	bra.s	.unit
.int:	move.l	a1,-(sp)
	jsr	FmtDec
	move.l	(sp)+,a1
.unit:	move.b	#' ',(a0)+
	move.b	(a1)+,(a0)+
	move.b	(a1)+,(a0)+
	clr.b	(a0)
	cmp.b	#' ',-1(a0)
	bne.s	.x
	clr.b	-(a0)
.x:	movem.l	(sp)+,d2
	rts

Units:	dc.b	"B ",0,"KB",0,"MB",0,"GB",0
	even

;--------------------------------------------------------------------
; FmtDate - d0 = seconds since 1978 as "28-Nov-26 22:19" at a0 (the
; system's format: DateToStr).  Out: a0 at the NUL
;--------------------------------------------------------------------
FmtDate:
	movem.l	d2/a2,-(sp)
	move.l	a0,a2
	lea	-48(sp),sp		; a DateTime, then the time's text
	move.l	d0,d2
	divu.l	#86400,d0
	move.l	d0,(sp)			; days
	mulu.l	#86400,d0
	sub.l	d0,d2
	divu.w	#60,d2
	moveq	#0,d1
	move.w	d2,d1
	move.l	d1,4(sp)		; minutes
	clr.l	8(sp)
	clr.w	12(sp)			; FORMAT_DOS
	clr.l	14(sp)
	move.l	a2,18(sp)
	lea	30(sp),a0
	move.l	a0,22(sp)
	move.l	sp,d1
	DOS	DateToStr
	move.l	a2,a0
.e:	tst.b	(a0)+
	bne.s	.e
	move.b	#' ',-1(a0)
	lea	30(sp),a1		; without the seconds
	moveq	#4,d0
.t:	move.b	(a1)+,(a0)+
	dbf	d0,.t
	clr.b	(a0)
	lea	48(sp),sp
	movem.l	(sp)+,d2/a2
	rts

;--------------------------------------------------------------------
; FtpError - g_Error from the session's error: ERR_FTP with the
; library's words (the server's for a refusal) in g_FtpMsg
;--------------------------------------------------------------------
FtpError:
	move.l	g_FtpSess(a4),a0
	move.l	vxs_Error(a0),d0
	lea	ErrMap(pc),a1		; the same as Velox's
.m:	move.w	(a1)+,d1
	bmi.s	.own
	cmp.w	d0,d1
	beq.s	.same
	addq.l	#2,a1
	bra.s	.m
.same:	move.w	(a1),d0
	move.l	d0,g_Error(a4)
	rts
.own:	lea	vxs_Reply(a0),a1
	cmp.l	#VXERR_REFUSED,d0	; the server's words
	beq.s	.words
	cmp.l	#VXERR_LOGIN,d0
	beq.s	.words
	VX	VxErrorText
	move.l	d0,a1
.words:	move.l	a1,a0
; SetMsg - g_Error = ERR_FTP, a0 = its text
SetMsg:	lea	fm_Msg(a5),a1
	move.l	#FTPMSG_MAX-1,d0
	jsr	StrCopyN
	SETERR	ERR_FTP
	rts

ErrMap:	dc.w	VXERR_NOMEM,ERR_NOMEM
	dc.w	VXERR_NOTCP,ERR_NOTCP
	dc.w	VXERR_RESOLVE,ERR_RESOLVE
	dc.w	VXERR_CONNECT,ERR_CONNECT
	dc.w	VXERR_SEND,ERR_SEND
	dc.w	VXERR_RECV,ERR_RECV
	dc.w	VXERR_TIMEOUT,ERR_TIMEOUT
	dc.w	VXERR_ABORT,ERR_ABORT
	dc.w	-1

;--------------------------------------------------------------------
; FtpExit - the session closed (no goodbye: quitting must not wait for
; a server), the library closed.  Before the socket library goes.
;--------------------------------------------------------------------
FtpExit:
	move.l	g_FtpSess(a4),d0
	beq.s	.lib
	move.l	d0,a0
	clr.l	g_FtpSess(a4)
	VX	VxFreeSession
.lib:	move.l	g_FtpMem(a4),d0
	beq.s	.m
	clr.l	g_FtpMem(a4)
	move.l	d0,a1
	EXEC	FreeVec
.m:	move.l	g_VxBase(a4),d0
	beq.s	.x
	clr.l	g_VxBase(a4)
	move.l	d0,a1
	EXEC	CloseLibrary
.x:	rts
