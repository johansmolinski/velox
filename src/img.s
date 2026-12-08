;
; img.s - images through datatypes.library
;
; After a page is shown, its <img> elements are queued.  The event loop
; loads one at a time (ImagesStep), so the window stays usable.  An
; image is fetched, written to T:, decoded by a picture datatype
; (remapped to the screen), then copied or scaled into a bitmap of our
; own; the datatype object is disposed of at once.  The ImageInfo hangs
; in the <img> element's aux slot (n_Data2).
;

	include	"velox.i"
	include	"graphics/scale.i"
	include	"dos/dostags.i"

; from datatypes/datatypesclass.i, datatypes.i and pictureclass.i (the
; first uses C-style 0x numbers that vasm does not take)
DTA_Dummy		equ	TAG_USER+$1000
DTA_GroupID		equ	DTA_Dummy+31
PDTA_BitMapHeader	equ	DTA_Dummy+201
PDTA_BitMap		equ	DTA_Dummy+202
PDTA_Remap		equ	DTA_Dummy+211
PDTA_Screen		equ	DTA_Dummy+212
PDTA_DestBitMap		equ	DTA_Dummy+215
PDTA_DestMode		equ	DTA_Dummy+251
PMODE_V43		equ	1
GID_PICTURE		equ	'pict'
DTM_PROCLAYOUT		equ	$0602
bmh_Width		equ	0
bmh_Height		equ	2
	include	"lvo/datatypes_lib.i"
	include	"lvo/timer_lib.i"

	xdef	BgFind,ImagesLoad,ImagesReap,ImagesReapNow,ImagesQuit
	xref	DcLoadImg,DcImgFree,DcFresh,DcCond,DcHash,DcStoreImg,PicFromCache,PbmKeepFree,HttpGet,StrCopy,StrCopyN,FmtDec
	xref	DcTouch,ElemStyle
	xref	TaskPoll,TaskWaitSig,TaskWaitLock,TaskBusy,TaskStart
	IFD	PROFILE
	xdef	ProfRead,ProfLog
	ENDC
	xdef	ImagesStop,ImagesStart,ImagesStep,ImagesPending,ImagesFree,ImagePaint
	xdef	ImgSrc
	xdef	ImgListFree,ImagesAgain,ImagesLazy,ImgIsLazy,ImgNoteBasis
	xref	DomAddAttr,AtLayW,UrlHash
	xref	MemRoom,PicFormat,DcPeek,CrashHere,CrashBye
	xref	PageAlloc,DomGetAttr,UrlResolve,HttpGetCached,ParseDec,BufFree
	xref	GuiProgSet,GuiBgCame
	xref	G,BusyEvents,PicInfo,PicDecode,PicFree,PalInit,PicToBitMap,PicAlloc,BufAppend,BufClear,GuiStatus,GuiRelayout,GuiRefresh,GuiPageWidth,GuiPaintImage
	xref	FmtDec,StrCopy,LogEvent,ImgNetHook
	xref	Hex8,StrIPrefix,BufAppendStr,BufAppendByte,DomNewNode,DomAddAttr
	xref	GifNext,GifEnd,PicFreeMem,SvgFindId
	xref	AtSrc,AtWidth,AtHeight,TabRec,DomAppend

MAX_IMAGES	equ	32767		; <img>s a page (PfWalk counts with dbf)
MAX_IMAGE	equ	2*1024*1024	; bytes of an image file for a datatype
RELAYOUT_EVERY	equ	4
MY_BMF_CLEAR	equ	1

	IFNE	bg_Info-n_Data2
	FAIL	"bg_Info must be where n_Data2 is (AddImage)"
	ENDIF

	section	code,code

;--------------------------------------------------------------------
; ImagesStart - queue the images of the page (after it is shown)
;--------------------------------------------------------------------
ImagesStart:
	movem.l	d2/a2-a3/a5,-(sp)
	clr.l	g_ImgCount(a4)
	clr.l	g_ImgNext(a4)
	clr.l	g_ImgLoaded(a4)
	clr.l	g_ImgRelayout(a4)
	clr.l	g_ImgLazy(a4)
	tst.l	g_NoImages(a4)
	bne.s	.x
	move.l	g_Doc(a4),d0
	beq.s	.x
	bsr	FavAdd			; (the page's icon: an image too)
	suba.l	a2,a2			; count them,
	bsr.s	ImgWalk
	move.l	g_ImgCount(a4),d0
	beq.s	.x
	clr.l	g_ImgCount(a4)
	lsl.l	#2,d0
	jsr	PageAlloc
	move.l	d0,g_ImgQueue(a4)
	beq.s	.x
	move.l	d0,a2			; then queue them
	bsr.s	ImgWalk
.x:	bsr	FavSync
	movem.l	(sp)+,d2/a2-a3/a5
	rts

; ImgWalk - the <img> elements of the page with a src to load (data:
; URLs too) and the <svg>s, in document order: g_ImgCount of them, each
; put in the queue at a2 (none if a2 = 0)
ImgWalk:
	move.l	g_Doc(a4),a5
	move.l	n_First(a5),a3
.walk:	move.l	a3,d0
	beq.s	.x
	cmp.b	#DN_ELEMENT,n_Type(a3)
	bne.s	.next
	cmp.w	#TAG_SVG,n_Tag(a3)	; (its content: not walked; hidden, a
	bne.s	.img			;  sprite sheet: not drawn)
	move.l	a3,a0
	bsr	ElemHidden
	bne.s	.next
	bra.s	.q
.img:	cmp.w	#TAG_IMG,n_Tag(a3)
	bne.s	.down
	move.l	a3,a0
	bsr	ImgSrc
	beq.s	.next
.q:	move.l	g_ImgCount(a4),d0
	cmp.l	#MAX_IMAGES,d0
	bhs.s	.x
	move.l	a2,d1
	beq.s	.c
	move.l	a3,(a2,d0.l*4)
.c:	addq.l	#1,g_ImgCount(a4)
	bra.s	.next
.down:	move.l	n_First(a3),d0
	beq.s	.next
	move.l	d0,a3
	bra.s	.walk
.next:	move.l	n_Next(a3),d0
	bne.s	.go
	move.l	n_Parent(a3),a3
	cmp.l	a5,a3
	beq.s	.x
	move.l	a3,d0
	beq.s	.x
	bra.s	.next
.go:	move.l	d0,a3
	bra.s	.walk
.x:	rts
AnSrc:	dc.b	"src",0
AnWidth:	dc.b	"width",0
AnHeight:	dc.b	"height",0
	even

;--------------------------------------------------------------------
; ImagesPending - Out: d0 = 1 if images are still to be loaded
;--------------------------------------------------------------------
ImagesPending:
	bsr	BgNext			; a background image to load?
	bne.s	.yes
	move.l	g_ImgNext(a4),d0
	cmp.l	g_ImgCount(a4),d0
	blo.s	.yes
	moveq	#0,d0
	rts
.yes:	moveq	#1,d0
	rts

;--------------------------------------------------------------------
; ImagesAgain - a kept page is shown again: the images ImagesStop left
; are to be loaded (ImagesLoad); those there are skipped
; Out: d0 = 1 if there are any (CCR set)
;--------------------------------------------------------------------
ImagesAgain:
	tst.l	g_ImgCut(a4)
	beq.s	.x
	clr.l	g_ImgCut(a4)
	clr.l	g_ImgNext(a4)
	move.l	g_BgList(a4),d0
.b:	beq.s	.y
	move.l	d0,a0
	cmp.l	#2,bg_State(a0)
	bne.s	.n
	clr.l	bg_State(a0)
.n:	move.l	bg_Next(a0),d0
	bra.s	.b
.y:	moveq	#1,d0
.x:	rts

;--------------------------------------------------------------------
; ChipFor - is there chip memory for a bitmap of d4 x d5 (8 planes) and
; CHIP_RESERVE more?  ChipRoom - for a piece of d0 bytes?  Pages kept
; for Back give theirs up for it.
; Out: d0 = 1 if so (CCR set)
;--------------------------------------------------------------------
ChipFor:
	move.l	d4,d0
	add.l	#15,d0
	lsr.l	#3,d0
	mulu.l	d5,d0
	lsl.l	#3,d0			; up to 8 planes
	add.l	#CHIP_RESERVE,d0
ChipRoom:
	moveq	#MEMF_CHIP,d1
	jmp	MemRoom

;--------------------------------------------------------------------
; ImagesStop - load no more images of this page (Esc)
;--------------------------------------------------------------------
ImagesStop:
	clr.l	g_ImgLazy(a4)		; (lazy ones: not when the view comes)
	move.l	g_BgList(a4),d0		; backgrounds: none more either
.bs:	beq.s	.bd
	move.l	d0,a0
	tst.l	bg_State(a0)
	bne.s	.bn
	moveq	#2,d1			; (left: ImagesAgain)
	move.l	d1,bg_State(a0)
	move.l	d1,g_ImgCut(a4)
.bn:	move.l	bg_Next(a0),d0
	bra.s	.bs
.bd:	move.l	g_ImgNext(a4),d0
	cmp.l	g_ImgCount(a4),d0
	bhs.s	.x
	move.l	g_ImgCount(a4),g_ImgNext(a4)
	moveq	#1,d0
	move.l	d0,g_ImgCut(a4)
	lea	LogImgStop(pc),a0
	suba.l	a1,a1
	jsr	LogEvent
	tst.l	g_ImgRelayout(a4)	; the sizes of those loaded
	beq.s	.st
	clr.l	g_ImgRelayout(a4)
	jsr	GuiRelayout
.st:	lea	MsgStopped(pc),a0
	jmp	GuiStatus
.x:	rts

;--------------------------------------------------------------------
; BgFind - the background image record of URL a0 (relative to a1, or
; to the page if a1 = 0): one record a URL, made the first time
; Out: d0 = record or 0 (CCR set)
;--------------------------------------------------------------------
BgFind:
	movem.l	a2-a3,-(sp)
	move.l	a0,a3			; (relative)
	move.l	a1,d0
	bne.s	.res
	lea	g_PageUrl(a4),a0	; the page, or its <base href>
	move.l	g_BaseHref(a4),d0
	beq.s	.base
	move.l	d0,a1
	lea	g_UrlTmp2(a4),a2
	jsr	UrlResolve
	lea	g_UrlTmp2(a4),a0
	tst.l	d0
	bne.s	.base
	lea	g_PageUrl(a4),a0
	bra.s	.base
.res:	move.l	d0,a0
.base:	move.l	a3,a1			; resolved: into g_LinkUrl? no: a buffer
	lea	g_BgAbs(a4),a2
	jsr	UrlResolve
	tst.l	d0
	beq.s	.no
	move.l	g_BgList(a4),a3		; known?
	sub.l	a2,a2			; (the last one)
.f:	move.l	a3,d0
	beq.s	.new
	lea	bg_Url(a3),a0
	lea	g_BgAbs(a4),a1
.c:	move.b	(a0)+,d0
	cmp.b	(a1)+,d0
	bne.s	.fn
	tst.b	d0
	bne.s	.c
	move.l	a3,d0			; yes
	bra.s	.x
.fn:	move.l	a3,a2
	move.l	bg_Next(a3),a3
	bra.s	.f
.new:	lea	g_BgAbs(a4),a0		; a new record, last in the list
	moveq	#-1,d0
.l:	addq.l	#1,d0
	tst.b	(a0)+
	bne.s	.l
	add.l	#bg_Url+1,d0
	jsr	PageAlloc
	beq.s	.x
	move.l	d0,a3
	lea	g_BgAbs(a4),a0
	lea	bg_Url(a3),a1
.cp:	move.b	(a0)+,(a1)+
	bne.s	.cp
	move.l	a2,d0
	beq.s	.first
	move.l	a3,bg_Next(a2)
	bra.s	.ok
.first:	move.l	a3,g_BgList(a4)
.ok:	move.l	a3,d0
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,a2-a3
	rts

; BgNext - the first background image record not tried yet
; Out: d0 = record or 0 (CCR set)
BgNext:
	move.l	g_BgList(a4),d0
.l:	beq.s	.x
	move.l	d0,a0
	tst.l	bg_State(a0)
	beq.s	.y
	move.l	bg_Next(a0),d0
	bra.s	.l
.y:	move.l	a0,d0
.x:	rts

;--------------------------------------------------------------------
; BgStep - load background image a5 (a record)
;--------------------------------------------------------------------
BgStep:
	movem.l	d2-d7/a2-a3/a5,-(sp)
	move.l	#1,bg_State(a5)
	lea	MsgBg(pc),a0
	jsr	GuiStatus
	move.l	#CHIP_RESERVE,d0
	bsr	ChipRoom
	beq	.x
	lea	bg_Url(a5),a0		; (the loader's own copy: the window
	lea	g_ImgUrl(a4),a1		;  uses g_LinkUrl meanwhile)
	move.l	#URL_MAX-1,d0
	jsr	StrCopyN
	bsr	BgKey
	tst.l	g_NoCache(a4)		; shown before: as it was shown, from
	bne.s	.net			; the disk cache (no decoding), unless
	lea	g_ImgKey(a4),a0		; it must be checked
	moveq	#1,d0
	jsr	DcLoadImg
	beq.s	.net
	tst.l	g_ImgNoCheck(a4)	; (Back/Forward: as it is)
	bne.s	.use
	jsr	DcFresh
	bne.s	.use
	jsr	DcImgFree
	bra.s	.net
.use:	bsr	DecLock
	beq.s	.uf
	bsr	BgCached
	bsr	DecUnlock
.uf:	jsr	DcImgFree
	bra.s	.free
.net:	lea	g_ImgUrl(a4),a0		; a data: URL: there already
	lea	SData(pc),a1
	jsr	StrIPrefix
	beq.s	.http
	move.l	a0,-(sp)
	lea	g_Resp+r_Body(a4),a0
	jsr	BufClear
	move.l	(sp)+,a0
	bsr	DataBody
	move.l	#200,d0
	bra.s	.got
.http:	bsr	ImgFetch
	bne.s	.got
	cmp.l	#ERR_ABORT,g_Error(a4)	; stopped for the user: again later
	bne.s	.free
	tst.l	g_Quit(a4)
	bne.s	.free
	clr.l	bg_State(a5)
	bra.s	.free
.got:	cmp.l	#200,d0
	bne.s	.free
	move.l	g_Resp+r_Body+buf_Len(a4),d0
	beq.s	.free
	move.l	g_Resp+r_Body+buf_Data(a4),a0
	jsr	PicInfo			; (Velox's own formats only)
	tst.l	d0
	beq.s	.free
	movem.l	d0-d1,-(sp)
	bsr	DecLock
	movem.l	(sp)+,d0-d1
	beq.s	.free
	bsr	DecodeBg
	bsr	DecUnlock
.free:	lea	g_Resp+r_Body(a4),a0
	jsr	BufFree
	moveq	#0,d0			; (log: decoded or not)
	tst.l	bg_Info(a5)
	beq.s	.lg
	moveq	#1,d0
.lg:	lea	LogBg(pc),a0
	lea	bg_Url(a5),a1
	jsr	LogEvent
	move.l	a5,a0			; a page's background: all of it
	jsr	GuiBgCame		; (a frame's too) painted again
	jsr	GuiRefresh
.x:	movem.l	(sp)+,d2-d7/a2-a3/a5
	rts

; ImgFetch - (BgStep, ImagesStep) g_ImgUrl fetched (HttpGetCached);
; window events and Ctrl-C can stop it
; Out: d0 = HTTP status or 0 (CCR set)
ImgFetch:
	move.l	g_WinSigMask(a4),d0
	or.l	#SIGBREAKF_CTRL_C,d0
	move.l	d0,g_AbortMask(a4)
	lea	ImgNetHook,a0
	move.l	a0,g_NetSigHook(a4)
	lea	g_ImgUrl(a4),a0
	jsr	HttpGetCached
	clr.l	g_NetSigHook(a4)
	tst.l	d0			; (the clr changed the flags)
	rts

; DecodeBg - decode background image a5 (natural size d0/d1), small
; ones tiled to 64 or more, into bg_Info
DecodeBg:
	movem.l	d2-d7,-(sp)
	move.l	d0,bg_W(a5)
	move.l	d1,bg_H(a5)
	tst.l	d0
	beq.s	.x
	tst.l	d1
	beq.s	.x
	cmp.l	#2048,d0		; (huge backgrounds: no)
	bhi.s	.x
	cmp.l	#2048,d1
	bhi.s	.x
	move.l	d1,-(sp)		; tiled size
	move.l	d0,d4
	bsr.s	.tile
	move.l	d4,d5
	move.l	(sp)+,d4
	bsr.s	.tile
	exg	d4,d5			; d4/d5 = width, height
	bsr	ChipFor			; chip memory for it?
	beq.s	.x
	jsr	PalInit
	move.l	d4,g_DecW(a4)
	move.l	d5,g_DecH(a4)
	clr.l	g_DecWant(a4)		; (tiles: the natural size)
	moveq	#1,d0
	move.l	d0,g_DecTile(a4)
	moveq	#0,d0			; the pixels for the disk cache (not
	tst.l	g_RespFrom(a4)		; from a cache: its validators and
	bne.s	.nk			; max-age are not g_Resp's)
	move.l	g_DcOn(a4),d0
.nk:	move.l	d0,g_PbmKeep(a4)
	lea	PicWork(pc),a0
	bsr	BgRun
	clr.l	g_PbmKeep(a4)
	move.l	d0,d7
	beq.s	.nt
	bsr	ImgStore		; (g_DecTile: the natural size kept)
.nt:	clr.l	g_DecTile(a4)
	tst.l	d7
	beq.s	.x
	moveq	#0,d6			; (no relayout)
	move.l	g_PbmMask(a4),a0
	bsr	AddImage		; (bg_Info is where a node's n_Data2 is)
.x:	movem.l	(sp)+,d2-d7
	rts
.tile:	cmp.l	#64,d4			; d4 times what makes 64 or more
	bhs.s	.t
	move.l	d4,d2
.tl:	add.l	d2,d4
	cmp.l	#64,d4
	blo.s	.tl
.t:	rts

; BgKey - g_ImgKey of background image g_ImgUrl: the URL, "|bf|" and
; the screen's colours (decoded, it is tiled to its natural size, and
; not dithered: "|bg|" was dithered)
BgKey:
	bsr	KeyUrl
	move.l	#'|bf|',(a1)+
	move.l	a1,a0
	bra	KeyEnd

; BgCached - give background record a5 the image DcLoadImg read (its
; natural size where an image's hash is: w << 16 | h)
BgCached:
	movem.l	d2-d7,-(sp)
	moveq	#0,d0
	move.w	g_DcHdr+dh_Hash(a4),d0
	move.l	d0,bg_W(a5)
	move.w	g_DcHdr+dh_Hash+2(a4),d0
	move.l	d0,bg_H(a5)
	move.l	g_DcHdr+dh_W(a4),d4
	move.l	g_DcHdr+dh_H(a4),d5
	bsr	ChipFor			; chip memory for it?
	beq.s	.x
	move.l	d4,g_DecW(a4)
	move.l	d5,g_DecH(a4)
	bsr	PixMask
	lea	PicCacheWork(pc),a0
	bsr	BgRun
	move.l	d0,d7
	beq.s	.x
	moveq	#0,d6			; (no relayout)
	move.l	g_PbmMask(a4),a0
	bsr	AddImage
	lea	LogBgCache(pc),a0	; (for tests)
	lea	bg_Url(a5),a1
	move.l	#$80000000,d0
	jsr	LogEvent
.x:	movem.l	(sp)+,d2-d7
	rts

LogBgCache:	dc.b	"bgcache",0
MsgBg:	dc.b	"Background image",0
LogBg:	dc.b	"bg",0
	even

;--------------------------------------------------------------------
; ImagesStep - load the next queued image
;--------------------------------------------------------------------
ImagesStep:
	movem.l	d2-d7/a2-a3/a5,-(sp)
	bsr	BgNext			; background images first: the look of
	beq.s	.img			; the page
	move.l	d0,a5
	bsr	BgStep
	bra	.x
.img:	move.l	g_ImgNext(a4),d0
	cmp.l	g_ImgCount(a4),d0
	bhs	.x
	addq.l	#1,g_ImgNext(a4)
	move.l	g_ImgQueue(a4),a0
	move.l	(a0,d0.l*4),a5		; a5 = <img>
	tst.l	n_Data2(a5)		; it has its image (an earlier copy's,
	beq.s	.new			; or the cache's)
	cmp.l	#2,g_ImgPass(a4)	; pass 2: to be checked?
	bne.s	.skip
	bclr	#NF_IMGCHECK,n_Flags(a5)
	bne	.check
.skip:	move.l	g_ImgNext(a4),d0
	cmp.l	g_ImgCount(a4),d0
	blo.s	.img
	bra	.done			; (the last: lay out again)
.new:	btst	#NF_IMGFAIL,n_Flags(a5)	; it failed before: again only in
	beq.s	.try			; pass 2 of a load (not Back)
	tst.l	g_ImgNoCheck(a4)
	bne.s	.skip
	cmp.l	#2,g_ImgPass(a4)
	bne.s	.skip
.try:	cmp.l	#2,g_ImgPass(a4)	; pass 1: the disk cache only
	beq.s	.later
	tst.l	g_NoCache(a4)
	bne.s	.skip
	bsr	ImgUrlKey
	beq.s	.skip
	lea	g_ImgKey(a4),a0
	jsr	DcLoadImg
	beq.s	.skip			; (not there: pass 2)
	bsr	DecLock
	beq.s	.cf
	bsr	ImgCached
.cf:	move.l	d0,-(sp)
	jsr	DcImgFree
	bsr	DecUnlock
	move.l	(sp)+,d0
	beq.s	.skip
	addq.l	#1,g_ImgLoaded(a4)
	bsr	ShareImage
	tst.l	g_ImgNoCheck(a4)	; Back/Forward: as it is
	bne	.done
	bsr	InlineIs		; (<svg>, data: URL: nothing to ask)
	bne	.done
	jsr	DcFresh			; fresh: nothing to ask
	bne	.done
	bset	#NF_IMGCHECK,n_Flags(a5)	; (checked in pass 2)
	bra	.done
.later:	move.l	a5,a0			; pass 2: loading=lazy, not near
	bsr	LazyLater		; the view: later
	bne	.skip
.status:	; status "Image 3 of 12"
	lea	g_StatusBuf(a4),a1
	lea	MsgImage(pc),a0
	jsr	StrCopy
	move.l	a1,a0
	move.l	g_ImgNext(a4),d0
	jsr	FmtDec
	move.l	a0,a1
	lea	MsgOf(pc),a0
	jsr	StrCopy
	move.l	a1,a0
	move.l	g_ImgCount(a4),d0
	jsr	FmtDec
	lea	g_StatusBuf(a4),a0
	jsr	GuiStatus
	move.l	g_ImgNext(a4),d0	; (and the progress bar)
	subq.l	#1,d0
	move.l	g_ImgCount(a4),d1
	jsr	GuiProgSet
	; enough chip memory left?
	move.l	#CHIP_RESERVE,d0
	bsr	ChipRoom
	beq	.done
	bsr	ImgUrlKey
	beq	.done
	bra.s	.fetch
.check:	; pass 2: an image shown from the disk cache, changed since?
	bsr	ImgUrlKey
	beq	.done
	lea	g_ImgKey(a4),a0		; (its validators and hash)
	moveq	#1,d0
	jsr	DcPeek
	beq	.done
	move.l	g_DcHdr+dh_Hash(a4),g_ImgHash(a4)
	jsr	DcCond			; changed since?  (304: no)
	lea	g_ImgUrl(a4),a0
	jsr	HttpGet
	cmp.l	#304,d0			; the same: fresh again
	bne.s	.n304
	lea	g_ImgKey(a4),a0
	moveq	#1,d0
	jsr	DcTouch
	bra	.free
.n304:	cmp.l	#200,d0
	bne	.free
	move.l	g_Resp+r_Body+buf_Data(a4),a0	; the same file again (no
	move.l	g_Resp+r_Body+buf_Len(a4),d0	;  validators): as it is
	jsr	DcHash
	cmp.l	g_ImgHash(a4),d0
	beq	.free
	subq.l	#1,g_ImgLoaded(a4)	; (another: shown instead)
	move.l	#200,d0
	bra.s	.got
.fetch:	; fetch (window events and Ctrl-C can stop it)
	bset	#NF_IMGFAIL,n_Flags(a5)	; (until it is there)
	bsr	InlineBody		; (<svg>, data: URL: there already)
	beq.s	.net
	move.l	#200,d0
	bra	.got
.net:	bsr	ImgFetch
	bne.s	.got
	cmp.l	#ERR_ABORT,g_Error(a4)	; stopped for the user: this image
	bne	.free			; again after the events
	tst.l	g_Quit(a4)
	bne	.free
	subq.l	#1,g_ImgNext(a4)
	bclr	#NF_IMGFAIL,n_Flags(a5)
	lea	g_Resp+r_Body(a4),a0
	jsr	BufFree
	bra	.x
.got:	cmp.l	#200,d0
	bne	.free
	move.l	g_Resp+r_Body+buf_Len(a4),d0
	beq	.free
	bsr	DecLock			; (the decoder: one image at a time)
	beq	.free
	move.l	g_Resp+r_Body+buf_Data(a4),a0	; Velox's own decoders
	move.l	g_Resp+r_Body+buf_Len(a4),d0
	jsr	PicInfo
	tst.l	d0
	beq.s	.dt
	bsr	DecodeOwn
	beq.s	.dt			; (not decoded: the datatypes may)
	lea	g_Resp+r_Body(a4),a0
	jsr	BufFree
	addq.l	#1,g_ImgLoaded(a4)
	bsr	ShareImage
	bra	.done
.dt:	; to a temporary file for the datatype (not too big a one;
	; Velox's own decoders take any: an animated GIF is long, its
	; first picture is all they read)
	cmp.l	#MAX_IMAGE,g_Resp+r_Body+buf_Len(a4)
	bhi	.free
	lea	TmpName(pc),a0
	move.l	a0,d1
	move.l	#MODE_NEWFILE,d2
	DOS	Open
	move.l	d0,d7
	beq	.free
	move.l	d7,d1
	move.l	g_Resp+r_Body+buf_Data(a4),d2
	move.l	g_Resp+r_Body+buf_Len(a4),d3
	DOS	Write
	move.l	d0,d6
	move.l	d7,d1
	DOS	Close
	lea	g_Resp+r_Body(a4),a0	; the file has it now
	jsr	BufFree
	tst.l	d6			; (Write returns -1 on error; the
					;  length check is done by the DT)
	bmi	.del
	bsr	Decode			; d0 = 1 if a5 got an image
	tst.l	d0
	beq.s	.del
	addq.l	#1,g_ImgLoaded(a4)
	bsr	ShareImage
.del:	lea	TmpName(pc),a0
	move.l	a0,d1
	DOS	DeleteFile
	bra.s	.done
.free:	lea	g_Resp+r_Body(a4),a0
	jsr	BufFree
.done:	bsr	DecUnlock
	tst.l	n_Data2(a5)		; (there: it did not fail)
	beq.s	.nf
	bclr	#NF_IMGFAIL,n_Flags(a5)
.nf:	; lay out again now and then, and at the end
	tst.l	g_ImgRelayout(a4)
	beq.s	.paint
	move.l	g_ImgNext(a4),d0
	cmp.l	g_ImgCount(a4),d0
	beq.s	.relay
	divul.l	#RELAYOUT_EVERY,d1:d0
	tst.l	d1
	bne.s	.paint
.relay:	clr.l	g_ImgRelayout(a4)
	jsr	GuiRelayout
	bra.s	.end
.paint:	move.l	n_Data2(a5),d0		; an image came, the layout the same:
	beq.s	.ref			; just it (and its copies) painted
	move.l	d0,a0
	jsr	GuiPaintImage
	bra.s	.end
.ref:	jsr	GuiRefresh
.end:	bsr	FavSync			; (the page's icon came?)
	move.l	g_ImgNext(a4),d0
	cmp.l	g_ImgCount(a4),d0
	blo.s	.x
	cmp.l	#2,g_ImgPass(a4)	; (all done: after pass 2)
	bne.s	.x
	lea	LogImages(pc),a0	; all done
	suba.l	a1,a1
	move.l	g_ImgLoaded(a4),d0
	jsr	LogEvent
	lea	g_TitleText(a4),a0
	jsr	GuiStatus
.x:	movem.l	(sp)+,d2-d7/a2-a3/a5
	rts

; ShareImage - give the <img>s still queued that show the same picture
; as <img> a5 (the same src and the same size from their styles: the
; same URL and size) a5's ImageInfo: fetched, decoded and in chip
; memory once, and all shown at once
ShareImage:
	movem.l	d2-d4/a2-a3,-(sp)
	cmp.w	#TAG_SVG,n_Tag(a5)	; (<svg>s: no src to tell them apart)
	beq.s	.x
	move.l	n_Data2(a5),a3		; a3 = the ImageInfo
	bsr	ImgBox
	move.l	d0,d3			; d3/d4 = its size and maxima
	move.l	d1,d4
	move.l	g_ImgNext(a4),d2
.l:	cmp.l	g_ImgCount(a4),d2
	bhs.s	.x
	move.l	g_ImgQueue(a4),a0
	move.l	(a0,d2.l*4),a2		; a2 = a queued <img>
	addq.l	#1,d2
	tst.l	n_Data2(a2)
	bne.s	.l
	bsr	SameSrc
	beq.s	.l
	move.l	a5,-(sp)
	move.l	a2,a5
	bsr	ImgBox
	move.l	(sp)+,a5
	cmp.l	d3,d0
	bne.s	.l
	cmp.l	d4,d1
	bne.s	.l
	move.l	a3,n_Data2(a2)
	addq.l	#1,g_ImgLoaded(a4)
	bra.s	.l
.x:	movem.l	(sp)+,d2-d4/a2-a3
	rts

; ElemHidden - is element a0 display: none (its style, CSS too)?
; Out: d0 = 1 if so (CCR set)
ElemHidden:
	movem.l	a2,-(sp)
	lea	-STYLE_SIZEOF(sp),sp
	move.l	sp,a2
	jsr	ElemStyle
	beq.s	.no
	cmp.b	#DISP_NONE,st_Display(sp)
	bne.s	.no
	moveq	#1,d0
	bra.s	.x
.no:	moveq	#0,d0
.x:	lea	STYLE_SIZEOF(sp),sp
	movem.l	(sp)+,a2
	tst.l	d0
	rts

; ImgSrc - the URL of <img> a0: its data-src (or data-lazy-src,
; data-original: what a site's script would put in its src), else src
; Out: d0 = it (the attribute's text) or 0 (CCR set)
ImgSrc:	movem.l	a2-a3,-(sp)
	move.l	a0,a2
	lea	LazyNames(pc),a3
.l:	tst.b	(a3)
	beq.s	.src
	move.l	a2,a0
	move.l	a3,a1
	jsr	DomGetAttr
	tst.l	d0
	beq.s	.n
	move.l	d0,a0
	tst.b	(a0)
	bne.s	.x
.n:	tst.b	(a3)+
	bne.s	.n
	bra.s	.l
.src:	move.l	a2,a0
	lea	AnSrc(pc),a1
	jsr	DomGetAttr
.x:	movem.l	(sp)+,a2-a3
	tst.l	d0
	rts
LazyNames:	dc.b	"data-src",0,"data-lazy-src",0,"data-original",0,0
	even

; SameSrc - do <img> a5 and a2 have the same URL (ImgSrc; or neither)?
; Out: d0 = 1 if so (CCR set)
SameSrc:
	move.l	a5,a0
	bsr.s	ImgSrc
	move.l	d0,-(sp)
	move.l	a2,a0
	bsr.s	ImgSrc
	move.l	(sp)+,a1		; a1 = a5's, d0 = a2's
	move.l	d0,a0
	move.l	a1,d1
	beq.s	.n1
	tst.l	d0
	beq.s	.no
.c:	move.b	(a0)+,d1
	cmp.b	(a1)+,d1
	bne.s	.no
	tst.b	d1
	bne.s	.c
.yes:	moveq	#1,d0
	rts
.n1:	tst.l	d0
	beq.s	.yes
.no:	moveq	#0,d0
	rts

TmpName:	dc.b	"T:velox-image",0
MsgImage:	dc.b	"Image ",0
MsgOf:		dc.b	" of ",0
LogImages:	dc.b	"images",0
LogImgStop:	dc.b	"imgstop",0
LogImgTime:	dc.b	"imgtime",0
LogImgConv:	dc.b	"imgconv",0
LogImgSize:	dc.b	"imgsize",0
MsgStopped:	dc.b	"Stopped",0
	even

;--------------------------------------------------------------------
; DecLock - (loader) the decoder for this tab: one image at a time is
; decoded (the decoder process, the bitmap making and its globals), so
; a tab's loader waits while another's decodes, or a stopped load's
; decoder still runs
; Out: d0 = 1, 0 if the loader is to stop (CCR set)
; DecUnlock - the decoder free again (if this tab has it)
;--------------------------------------------------------------------
DecLock:
	move.l	g_TabId(a4),d1
.l:	move.l	g_DecLock(a4),d0
	beq.s	.take
	cmp.l	d1,d0
	beq.s	.ok
	tst.l	g_TkIn(a4)		; (not in a loader: no other runs)
	beq.s	.take
	move.l	d1,-(sp)
	lea	g_DecLock(a4),a0
	jsr	TaskWaitLock
	movem.l	(sp)+,d1
	bne.s	.l
	moveq	#0,d0
	rts
.take:	move.l	d1,g_DecLock(a4)
.ok:	moveq	#1,d0
	rts

DecUnlock:
	move.l	g_TabId(a4),d0
	cmp.l	g_DecLock(a4),d0
	bne.s	.x
	clr.l	g_DecLock(a4)
.x:	rts

; PixMask - g_DecPixMask: the mask of the cached pixels DcLoadImg read
; (after them), or 0
PixMask:
	moveq	#0,d0
	tst.l	g_DcHdr+dh_Mask(a4)
	beq.s	.x
	move.l	g_DcImg(a4),d0
	add.l	g_DcHdr+dh_Len(a4),d0
.x:	move.l	d0,g_DecPixMask(a4)
	rts

;--------------------------------------------------------------------
; BgRun - run a decoding job: decoding takes a while on a 68020, so a
; process of its own (at a lower priority) does it, while this one
; keeps serving the window (BusyEvents).  Without the process the job
; runs here.
; In:  a0 = the job (sets g_DecObj)
; Out: d0 = g_DecObj
;--------------------------------------------------------------------
BgRun:
	movem.l	d2,-(sp)
	move.l	a0,g_DecJob(a4)
	clr.l	g_DecObj(a4)
	lea	g_Resp+r_Body(a4),a0	; what it reads: the decoder's (the
	lea	g_DecBody(a4),a1	; process runs on while another tab
	bsr.s	.move			; is in G)
	move.l	g_DcImg(a4),g_DecDcImg(a4)
	clr.l	g_DcImg(a4)
	moveq	#-1,d0
	EXEC	AllocSignal
	move.l	d0,d2			; d2 = signal
	bmi.s	.here
	moveq	#0,d0
	bset	d2,d0
	move.l	d0,g_DecSig(a4)
	suba.l	a1,a1
	EXEC	FindTask
	move.l	d0,g_DecTask(a4)
	move.l	#DecTags,d1
	DOS	CreateNewProc
	tst.l	d0
	beq.s	.noproc
	tst.l	g_TkIn(a4)		; in the loader: the event loop runs
	beq.s	.wait			; meanwhile
	move.l	g_DecSig(a4),d0
	jsr	TaskWaitSig
	tst.l	d0
	bne.s	.done
	; stopped: the decoder goes on; what it makes is freed when it ends
	; (DecReap), and the body and pixels it reads are its own until
	; then, and so is the decoder (g_DecLock)
	move.l	d2,g_DecSigBit(a4)
	moveq	#1,d0
	move.l	d0,g_DecOrphan(a4)
	moveq	#-1,d0
	move.l	d0,g_DecLock(a4)
	moveq	#0,d0
	bra.s	.x0
.wait:	move.l	g_DecSig(a4),d0
	tst.l	g_TaCount(a4)		; events kept for the event loop:
	bne.s	.w			; the window waits for them
	or.l	g_WinSigMask(a4),d0
.w:	EXEC	Wait
	and.l	g_DecSig(a4),d0
	bne.s	.done
	moveq	#0,d0
	jsr	BusyEvents
	bra.s	.wait
.noproc:
	bsr.s	.free
.here:	move.l	g_DecJob(a4),a0
	jsr	(a0)
	bra.s	.x
.done:	bsr.s	.free
.x:	lea	g_DecBody(a4),a0	; what it read: back
	lea	g_Resp+r_Body(a4),a1
	bsr.s	.move
	move.l	g_DecDcImg(a4),g_DcImg(a4)
	clr.l	g_DecDcImg(a4)
	move.l	g_DecObj(a4),d0
.x0:	movem.l	(sp)+,d2
	rts
.free:	move.l	d2,d0
	EXEC	FreeSignal
	rts
.move:	move.l	(a0),(a1)+		; (buffer a0 moved to a1, a0 cleared)
	move.l	4(a0),(a1)+
	move.l	8(a0),(a1)
	clr.l	(a0)+
	clr.l	(a0)+
	clr.l	(a0)
	rts

;--------------------------------------------------------------------
; DecReapWait - a decoder process left running by a stopped load: wait
; for it (in the loader: the event loop runs meanwhile) and free what it
; made.  Before the next decode, which uses the same globals.  Also
; ImagesQuit, when Velox quits.
; Out: d0 = 0 if stopped while waiting (CCR set)
;--------------------------------------------------------------------
ImagesQuit:
DecReapWait:
	tst.l	g_DecOrphan(a4)
	beq.s	.ok
	move.l	g_DecSig(a4),d0
	tst.l	g_TkIn(a4)
	beq.s	.own
	jsr	TaskWaitSig
	tst.l	d0
	beq.s	.x
	bra.s	.reap
.own:	EXEC	Wait
.reap:	bsr.s	DecReap
.ok:	moveq	#1,d0
.x:	rts

;--------------------------------------------------------------------
; DecReap - the orphaned decoder has ended (its signal came): free its
; bitmap or datatype object, the body it read and the signal
;--------------------------------------------------------------------
ImagesReapNow:
DecReap:
	tst.l	g_DecOrphan(a4)
	beq.s	.x
	clr.l	g_DecOrphan(a4)
	clr.l	g_DecLock(a4)		; (free again)
	move.l	g_DecObj(a4),d0
	beq.s	.nobj
	clr.l	g_DecObj(a4)
	lea	DecodeWork(pc),a0
	cmp.l	g_DecJob(a4),a0
	beq.s	.dt
	move.l	g_DecFrames(a4),d1	; an animation: all its frames
	beq.s	.one
	clr.l	g_DecFrames(a4)
	move.l	d1,a0
	move.l	g_PbmW(a4),d0
	move.l	g_PbmH(a4),d1
	bsr	FramesFree
	clr.l	g_PbmMask(a4)
	bra.s	.nobj
.one:	move.l	d0,-(sp)		; Velox's decoders: a bitmap and its
	GFX	WaitBlit		; mask
	move.l	(sp)+,a0
	GFX	FreeBitMap
	move.l	g_PbmMask(a4),d0
	beq.s	.nobj
	clr.l	g_PbmMask(a4)
	move.l	d0,a0
	move.l	g_PbmW(a4),d0
	move.l	g_PbmH(a4),d1
	GFX	FreeRaster
	bra.s	.nobj
.dt:	move.l	d0,a0
	move.l	g_DataTypesBase(a4),a6
	jsr	_LVODisposeDTObject(a6)
.nobj:	lea	g_DecBody(a4),a0
	jsr	BufFree
	jsr	PbmKeepFree
	move.l	g_DecDcImg(a4),d0
	beq.s	.ni
	clr.l	g_DecDcImg(a4)
	move.l	d0,a1
	EXEC	FreeVec
.ni:
	move.l	g_DecSigBit(a4),d0
	EXEC	FreeSignal
.x:	rts

;--------------------------------------------------------------------
; ImagesLoad - (the loader) load the page's background images and
; images, one after the other; the window comes first (TaskPoll).
; Images with loading=lazy are fetched only when the view is near them
; (LazyLater): those it came near to meanwhile, after the others.
;--------------------------------------------------------------------
ImagesLoad:
	moveq	#1,d0			; pass 1: those in the disk cache, all
	move.l	d0,g_ImgPass(a4)	; shown at once; pass 2: the others
ImgRun:					; fetched, those shown from the cache
.l:	jsr	TaskPoll		; checked (not for Back/Forward:
	bne.s	.stop			; g_ImgNoCheck)
	bsr	DecReapWait
	beq.s	.stop			; (a decoder of a stopped load)
	bsr	ImagesPending
	bne.s	.step
	cmp.l	#2,g_ImgPass(a4)
	beq.s	.end
	moveq	#2,d0
	move.l	d0,g_ImgPass(a4)
.p2:	clr.l	g_ImgNext(a4)
	clr.l	g_ImgLazy(a4)
	bra.s	.l
.step:	bsr	ImagesStep
	tst.l	g_TkAbort(a4)
	beq.s	.l
.stop:	bra	ImagesStop
.end:	tst.l	g_ImgLazy(a4)		; lazy ones left: the view came near
	beq.s	.x			; some meanwhile?
	bsr	LazyMark
	bne.s	.p2
.x:	rts

;--------------------------------------------------------------------
; ImagesLazy - (event loop, INTUITICKS) the view came near images left
; for later (loading=lazy): they are loaded now
;--------------------------------------------------------------------
ImagesLazy:
	tst.l	g_ImgLazy(a4)
	beq.s	.x
	jsr	TaskBusy
	bne.s	.x
	bsr	LazyMark
	beq.s	.x
	lea	LazyJob(pc),a0
	jmp	TaskStart
.x:	rts

; LazyJob - (the loader's job) the images the view came near
LazyJob:
	moveq	#2,d0			; (the page shown loads)
	move.l	d0,g_LoadPhase(a4)
	move.l	d0,g_ImgNoCheck(a4)	; (checked when the page came)
	move.l	d0,g_ImgPass(a4)
	clr.l	g_ImgNext(a4)
	clr.l	g_ImgLazy(a4)
	bsr	ImgRun
	clr.l	g_LoadPhase(a4)
	rts

;--------------------------------------------------------------------
; LazyLater - (ImagesStep, pass 2) is <img> a0 one to fetch later: its
; loading=lazy and the view not near it?  Not in a page of frames.  It
; is counted (g_ImgLazy) and left (g_ImgCut: a page kept or saved
; loads it again when it is shown).
; Out: d0 = 1 if so (CCR set)
;--------------------------------------------------------------------
LazyLater:
	movem.l	a2,-(sp)
	move.l	a0,a2
	tst.l	g_FrCount(a4)
	bne.s	.no
	btst	#NF_NEAR,n_Flags(a2)
	bne.s	.no
	bsr	ImgIsLazy
	beq.s	.no
	bsr	LazyMark
	btst	#NF_NEAR,n_Flags(a2)
	bne.s	.no
	addq.l	#1,g_ImgLazy(a4)
	moveq	#1,d0
	move.l	d0,g_ImgCut(a4)
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,a2
	rts

;--------------------------------------------------------------------
; ImgIsLazy - In: a0 = <img>; Out: d0 = 1 if its loading is "lazy"
; (CCR set)
;--------------------------------------------------------------------
ImgIsLazy:
	lea	AnLoading(pc),a1
	jsr	DomGetAttr
	tst.l	d0
	beq.s	.x
	move.l	d0,a0
	lea	SLazy(pc),a1
	jsr	StrIPrefix
	beq.s	.x
	tst.b	(a0)
	bne.s	.no
	moveq	#1,d0
	rts
.no:	moveq	#0,d0
.x:	rts

AnLoading:	dc.b	"loading",0
SLazy:		dc.b	"lazy",0
	even

;--------------------------------------------------------------------
; LazyMark - the images (their runs) from a view's height above the
; view to one below it are near (NF_NEAR, for good).  Only when the
; runs, the scroll position or the view's height changed.
; Out: d0 = how many became near that are not loaded (CCR set)
;--------------------------------------------------------------------
LazyMark:
	movem.l	d2-d4,-(sp)
	move.l	g_Runs+buf_Data(a4),d0
	move.l	g_ScrollY(a4),d1
	move.l	g_PageH(a4),d2
	cmp.l	g_LazyRuns(a4),d0
	bne.s	.do
	cmp.l	g_LazyY(a4),d1
	bne.s	.do
	cmp.l	g_LazyH(a4),d2
	bne.s	.do
	moveq	#0,d0
	bra.s	.x
.do:	move.l	d0,g_LazyRuns(a4)
	move.l	d1,g_LazyY(a4)
	move.l	d2,g_LazyH(a4)
	move.l	d1,d3
	sub.l	d2,d3			; d3 = the top,
	move.l	d1,d4
	add.l	d2,d4
	add.l	d2,d4			; d4 = the bottom
	moveq	#0,d2			; d2 = how many
	move.l	d0,a0
	move.l	g_Runs+buf_Len(a4),d1
	add.l	a0,d1			; d1 = the runs' end
.r:	cmp.l	d1,a0
	bhs.s	.e
	cmp.b	#RT_IMAGE,ru_Type(a0)
	bne.s	.n
	move.l	ru_Y(a0),d0
	cmp.l	d4,d0
	bgt.s	.n
	move.w	ru_H(a0),a1
	add.l	a1,d0
	cmp.l	d3,d0
	blt.s	.n
	move.l	ru_Text(a0),a1
	bset	#NF_NEAR,n_Flags(a1)
	bne.s	.n
	tst.l	n_Data2(a1)
	bne.s	.n
	addq.l	#1,d2
.n:	lea	RUN_SIZEOF(a0),a0
	bra.s	.r
.e:	move.l	d2,d0
.x:	movem.l	(sp)+,d2-d4
	rts

;--------------------------------------------------------------------
; ImagesReap - (event loop) Out: d0 = the signal of a decoder left
; running while the loader is idle, to wait for (0: none);
; ImagesReapNow - it came: free what it made (DecReap)
;--------------------------------------------------------------------
ImagesReap:
	moveq	#0,d0
	tst.l	g_DecOrphan(a4)
	beq.s	.x
	move.l	g_DecSig(a4),d0
.x:	rts

;--------------------------------------------------------------------
; ImgUrlKey - g_ImgUrl, g_ImgKey of <img> a5 (its src against the page)
; Out: d0 = 0 if it has none (CCR set)
;--------------------------------------------------------------------
ImgUrlKey:
	move.l	a2,-(sp)
	bsr	InlineBody		; <svg>, data: URL: "inline:HASH"
	beq.s	.url
	move.l	g_Resp+r_Body+buf_Data(a4),a0
	move.l	g_Resp+r_Body+buf_Len(a4),d0
	jsr	DcHash
	move.l	d0,-(sp)
	lea	g_Resp+r_Body(a4),a0
	jsr	BufFree
	lea	SInline(pc),a0
	lea	g_ImgUrl(a4),a1
	jsr	StrCopy
	move.l	a1,a0
	move.l	(sp)+,d0
	jsr	Hex8
	clr.b	(a0)
	bsr	ImgKey
	moveq	#1,d0
	bra.s	.x
.url:	move.l	a5,a0
	bsr	ImgSrc
	beq.s	.x
	move.l	d0,a1
	lea	g_PageUrl(a4),a0
	lea	g_LinkUrl(a4),a2
	jsr	UrlResolve
	tst.l	d0
	beq.s	.x
	lea	g_LinkUrl(a4),a0	; (the loader's own copy: the window
	lea	g_ImgUrl(a4),a1		;  uses g_LinkUrl meanwhile)
	move.l	#URL_MAX-1,d0
	jsr	StrCopyN
	bsr	ImgKey
	moveq	#1,d0
.x:	move.l	(sp)+,a2
	rts

;--------------------------------------------------------------------
; ImgKey - g_ImgKey = the disk cache key of <img> a5 (URL g_ImgUrl): the
; URL, its width= and height=, the widest it may be and the screen's
; colours: what decides how it is shown
;--------------------------------------------------------------------
ImgKey:
	movem.l	a2,-(sp)
	bsr	KeyUrl
	move.l	a1,a2
	bsr	ImgBox			; "|size|maxima|"
	move.l	d1,-(sp)
	move.b	#'|',(a2)+
	move.l	a2,a0
	jsr	FmtDec
	move.b	#'|',(a0)+
	move.l	(sp)+,d0
	jsr	FmtDec
	move.l	a0,a2
	move.b	#'|',(a2)+
	jsr	GuiPageWidth
	move.l	a2,a0
	jsr	FmtDec
	move.b	#'|',(a0)+
	movem.l	(sp)+,a2
; KeyEnd - (ImgKey, BgKey) the key's end at a0: the screen's colours
; (g_PalSig), and it is valid (g_ImgKeyOk)
KeyEnd:
	move.l	g_PalSig(a4),d0
	jsr	FmtDec
	clr.b	(a0)
	moveq	#1,d0
	move.l	d0,g_ImgKeyOk(a4)
	rts

; KeyUrl - (ImgKey, BgKey) g_ImgKey begun: g_ImgUrl (not valid yet), and
; the screen's colours known (PalInit: g_PalSig)
; Out: a1 = after it
KeyUrl:
	clr.l	g_ImgKeyOk(a4)
	jsr	PalInit
	lea	g_ImgUrl(a4),a0
	lea	g_ImgKey(a4),a1
	jmp	StrCopy

;--------------------------------------------------------------------
; ImgCached - give <img> a5 the image DcLoadImg read (shown as it was:
; the bitmap is made in the decoder process)
; Out: d0 = 1 if it got it (CCR set)
;--------------------------------------------------------------------
ImgCached:
	movem.l	d2-d7,-(sp)
	move.l	g_DcHdr+dh_Hash(a4),g_ImgHash(a4)
	move.l	g_DcHdr+dh_W(a4),d4
	move.l	g_DcHdr+dh_H(a4),d5
	move.l	d4,g_DecW(a4)
	move.l	d5,g_DecH(a4)
	moveq	#1,d6			; the size its style gives: the
	bsr	ImgBox			; layout stays
	move.l	d4,d1
	swap	d1
	move.w	d5,d1
	cmp.l	d0,d1
	bne.s	.d6
	moveq	#0,d6
.d6:	bsr	PixMask
	lea	PicCacheWork(pc),a0
	bsr	BgRun
	move.l	d0,d7
	beq.s	.x
	move.l	g_PbmMask(a4),a0
	bsr	AddImage
	beq.s	.x
	lea	LogImgCache(pc),a0	; (for tests)
	lea	g_ImgUrl(a4),a1
	move.l	#$80000000,d0
	jsr	LogEvent
	moveq	#1,d0
.x:	movem.l	(sp)+,d2-d7
	rts

; PicCacheWork - (a job for BgRun) the bitmap of the cached pixels
PicCacheWork:
	move.l	g_DecDcImg(a4),a0
	move.l	g_DecPixMask(a4),a1
	move.l	g_DecW(a4),d0
	move.l	g_DecH(a4),d1
	jsr	PicFromCache
	move.l	d0,g_DecObj(a4)
	rts

;--------------------------------------------------------------------
; ImgStore - after a decode: keep the image as shown (g_PbmSave, the
; mask) in the disk cache, with the hash of the file it came from
;--------------------------------------------------------------------
ImgStore:
	movem.l	a2,-(sp)
	tst.l	g_PbmSave(a4)
	beq.s	.x
	tst.l	g_ImgKeyOk(a4)
	beq.s	.x
	move.l	g_PbmW(a4),g_DcHdr+dh_W(a4)
	move.l	g_PbmH(a4),g_DcHdr+dh_H(a4)
	move.l	g_PalSig(a4),g_DcHdr+dh_Mode(a4)
	clr.l	g_DcHdr+dh_Mask(a4)
	move.l	g_PbmMask(a4),a2
	move.l	a2,d0
	beq.s	.nm
	move.l	g_PbmMaskBPR(a4),d0
	mulu.l	g_PbmH(a4),d0
	move.l	d0,g_DcHdr+dh_Mask(a4)
.nm:	move.l	g_Resp+r_Body+buf_Data(a4),a0
	move.l	g_Resp+r_Body+buf_Len(a4),d0
	jsr	DcHash
	tst.l	g_DecTile(a4)		; a background (record a5): its
	beq.s	.h			; natural size instead (BgCached)
	move.l	bg_W(a5),d0
	swap	d0
	move.w	bg_H+2(a5),d0
.h:	move.l	d0,g_DcHdr+dh_Hash(a4)
	move.l	g_PbmW(a4),d1		; the pixels: pens or ARGB
	mulu.l	g_PbmH(a4),d1
	tst.l	g_CgxBase(a4)
	beq.s	.p
	lsl.l	#2,d1
.p:	lea	g_ImgKey(a4),a0
	move.l	g_PbmSave(a4),a1
	jsr	DcStoreImg
.x:	jsr	PbmKeepFree
	movem.l	(sp)+,a2
	rts

LogImgCache:	dc.b	"imgcache",0
	even

; DecodeChild - the decoder process
DecodeChild:
	lea	G,a4
	jsr	CrashHere		; (its crashes reported)
	move.l	g_DecJob(a4),a0
	jsr	(a0)
	jsr	CrashBye
	EXEC	Forbid			; (gone before Velox can go on)
	move.l	g_DecTask(a4),a1
	move.l	g_DecSig(a4),d0
	EXEC	Signal
	moveq	#0,d0
	rts

; DecodeWork - NewDTObject, DTM_PROCLAYOUT; the object to g_DecObj
DecodeWork:
	movem.l	a2-a3,-(sp)
	move.l	g_DataTypesBase(a4),a6
	lea	TmpName(pc),a0		; NewDTObjectA(d0 = name, a0 = tags)
	move.l	a0,d0
	lea	DtTags,a0
	jsr	_LVONewDTObjectA(a6)
	tst.l	d0
	beq.s	.x
	move.l	d0,-(sp)
	lea	g_DtMsg(a4),a3		; DTM_PROCLAYOUT: remap to the screen
	move.l	#DTM_PROCLAYOUT,(a3)
	clr.l	4(a3)
	move.l	#1,8(a3)
	move.l	d0,a0
	suba.l	a1,a1
	suba.l	a2,a2
	move.l	g_DataTypesBase(a4),a6
	jsr	_LVODoDTMethodA(a6)
	move.l	(sp)+,g_DecObj(a4)
.x:	movem.l	(sp)+,a2-a3
	rts

;--------------------------------------------------------------------
; DecRoom - (DecodeOwn) memory for the decoded pixels (4 bytes each,
; and 64 KB more): pages kept for Back give theirs up for it, as the
; decoder's process cannot make room itself.  A JPEG is decoded at
; 1/2, 1/4 or 1/8 if that is still as wide as wanted (g_DecWant).
; In:  d2/d3 = the natural size
;--------------------------------------------------------------------
DecRoom:
	movem.l	d2-d3,-(sp)
	tst.l	g_DcImg(a4)		; (its pixels from the disk cache)
	bne.s	.x
	move.l	g_Resp+r_Body+buf_Data(a4),a0
	move.l	g_Resp+r_Body+buf_Len(a4),d0
	jsr	PicFormat
	cmp.l	#PF_JPEG,d0
	bne.s	.n
	move.l	g_DecWant(a4),d1
	beq.s	.n
	moveq	#3-1,d0
.h:	move.l	d2,d1
	lsr.l	#1,d1
	cmp.l	g_DecWant(a4),d1
	blo.s	.n
	move.l	d1,d2
	lsr.l	#1,d3
	dbf	d0,.h
.n:	cmp.l	#PIC_MAXSIDE,d2		; (larger: not decoded)
	bhi.s	.x
	cmp.l	#PIC_MAXSIDE,d3
	bhi.s	.x
	mulu.l	d3,d2
	lsl.l	#2,d2
	add.l	#65536,d2
	move.l	d2,d0
	move.l	g_MemFast(a4),d1
	jsr	MemRoom
.x:	movem.l	(sp)+,d2-d3
	rts

;--------------------------------------------------------------------
; DecodeOwn - make the image of <img> a5 from the body (g_Resp) with
; Velox's decoders
; In:  d0/d1 = its natural size (PicInfo)
; Out: d0 = 1 if a5 got an image (CCR set)
;--------------------------------------------------------------------
DecodeOwn:
	movem.l	d2-d7/a2-a3,-(sp)
	move.l	d0,d2
	move.l	d1,d3
	bsr	WantedSize		; d4/d5 = the size, d6
	beq.s	.fail
	jsr	PalInit
	move.l	d4,g_DecW(a4)
	move.l	d5,g_DecH(a4)
	move.l	d4,d1			; decode at least this wide, and wide
	tst.l	d3			; enough for the height (h * w0 / h0)
	beq.s	.ww
	move.l	d5,d0
	mulu.l	d2,d0
	divu.l	d3,d0
	cmp.l	d1,d0
	bls.s	.ww
	move.l	d0,d1
.ww:	move.l	d1,g_DecWant(a4)
	bsr	DecRoom
	bsr	Ticks			; (the time it takes: logged for tests)
	move.l	d0,g_DecT0(a4)
	move.l	g_DcOn(a4),g_PbmKeep(a4)	; (the pixels: for the disk cache)
	lea	PicWork(pc),a0
	bsr	BgRun			; d0 = bitmap
	move.l	d0,d7
	clr.l	g_PbmKeep(a4)
	tst.l	d7
	beq.s	.nokeep
	tst.l	g_DecFrames(a4)		; (an animation: not kept, its
	beq.s	.st			;  frames are not)
	jsr	PbmKeepFree
	bra.s	.nokeep
.st:	bsr	ImgStore
.nokeep:
	bsr	Ticks
	move.l	d0,-(sp)
	move.l	g_DecT1(a4),d0		; decoding,
	sub.l	g_DecT0(a4),d0
	lea	LogImgTime(pc),a0
	suba.l	a1,a1
	jsr	LogEvent
	move.l	(sp)+,d0		; making the bitmap
	sub.l	g_DecT1(a4),d0
	lea	LogImgConv(pc),a0
	suba.l	a1,a1
	jsr	LogEvent
	IFD	PROFILE
	bsr	ProfLog
	ENDC
	tst.l	d7
	beq.s	.fail
	move.l	g_PbmMask(a4),a0
	bsr	AddImage
	beq.s	.x
	move.l	g_DecFrames(a4),d1	; an animation: its frames
	beq.s	.x
	clr.l	g_DecFrames(a4)
	move.l	n_Data2(a5),a0
	move.l	d1,im_Frames(a0)
	move.l	d1,a1			; (the first's time from now)
	move.l	4+fr_Ticks(a1),d1
	add.l	g_AnimTicks(a4),d1
	move.l	d1,im_Due(a0)
	bra.s	.x
.fail:	moveq	#0,d0
.x:	tst.l	d0			; (the result: its CCR)
	movem.l	(sp)+,d2-d7/a2-a3
	rts

; PicWork - (a job for BgRun) decode the body, make the bitmap of
; g_DecW x g_DecH: g_DecObj = bitmap (g_PbmMask its mask) or 0
PicWork:
	clr.l	g_DecObj(a4)
	clr.l	g_DecFrames(a4)
	clr.l	g_GifPos(a4)		; (a GIF sets it: frames may follow)
	move.l	g_DecBody+buf_Data(a4),a0
	move.l	g_DecBody+buf_Len(a4),d0
	move.l	g_DecWant(a4),d1
	jsr	PicDecode
	beq.s	.x
	tst.l	g_DecTile(a4)		; a background: tiled
	beq.s	.nt
	bsr	PicTile
	beq.s	.nb
.nt:	bsr	Ticks			; (decoded: the time, for tests)
	move.l	d0,g_DecT1(a4)
	move.l	g_DecW(a4),d0
	move.l	g_DecH(a4),d1
	jsr	PicToBitMap
	move.l	d0,g_DecObj(a4)
	beq.s	.nb
	tst.l	g_GifPos(a4)		; an animated GIF: its frames
	beq.s	.nb
	bsr	Frames
.nb:	jsr	GifEnd
	jsr	PicFree
.x:	rts

;--------------------------------------------------------------------
; Frames - (PicWork, the decoder process) the frames of an animated GIF
; as bitmaps, the first one made already (g_DecObj, g_PbmMask): into
; g_DecFrames if there are two or more (MAX_FRAMES at most, as many as
; FRAMES_CHIP and the chip memory free allow)
;--------------------------------------------------------------------
Frames:
	movem.l	d2-d6/a2,-(sp)
	move.l	#4+MAX_FRAMES*FR_SIZEOF,d0
	jsr	PicAlloc
	tst.l	d0
	beq	.x
	move.l	d0,a2			; a2 = the table
	move.l	g_DecObj(a4),4+fr_BitMap(a2)	; the first
	move.l	g_PbmMask(a4),4+fr_Mask(a2)
	bsr	.ticks
	move.l	d0,4+fr_Ticks(a2)
	moveq	#1,d2			; d2 = frames
	move.l	g_PbmMask(a4),d4	; (the first's mask and kept pixels:
	move.l	g_PbmSave(a4),d5	;  back after)
	clr.l	g_PbmSave(a4)
	move.l	g_PbmKeep(a4),d6
	clr.l	g_PbmKeep(a4)
	move.l	g_DecW(a4),d3		; d3 = a frame's chip bytes, about:
	add.l	#15,d3			; its planes and mask
	lsr.l	#3,d3
	mulu.l	g_DecH(a4),d3
	move.l	g_PalDepth(a4),d0
	cmp.l	#8,d0
	bls.s	.d
	moveq	#8,d0			; (true colour: in fast memory, as
.d:	addq.l	#1,d0			;  if 8)
	mulu.l	d0,d3
.l:	cmp.l	#MAX_FRAMES,d2
	bhs.s	.e
	move.l	d3,d0			; room for one more?
	mulu.l	d2,d0
	cmp.l	#FRAMES_CHIP,d0
	bhi.s	.e
	move.l	#MEMF_CHIP|MEMF_LARGEST,d1
	EXEC	AvailMem
	move.l	d3,d1
	add.l	#CHIP_RESERVE,d1
	cmp.l	d1,d0
	blo.s	.e
	move.l	g_DecBody+buf_Data(a4),a0	; the next onto the canvas
	move.l	g_DecBody+buf_Len(a4),d0
	jsr	GifNext
	beq.s	.e
	move.l	g_DecW(a4),d0
	move.l	g_DecH(a4),d1
	jsr	PicToBitMap
	tst.l	d0
	beq.s	.e
	move.l	d2,d1
	mulu.w	#FR_SIZEOF,d1
	lea	4(a2,d1.l),a0
	move.l	d0,fr_BitMap(a0)
	move.l	g_PbmMask(a4),fr_Mask(a0)
	move.l	a0,-(sp)
	bsr.s	.ticks
	move.l	(sp)+,a0
	move.l	d0,fr_Ticks(a0)
	addq.l	#1,d2
	bra.s	.l
.e:	move.l	d4,g_PbmMask(a4)
	move.l	d5,g_PbmSave(a4)
	move.l	d6,g_PbmKeep(a4)
	cmp.l	#2,d2
	bhs.s	.yes
	move.l	a2,a1			; one: no animation
	jsr	PicFreeMem
	bra.s	.x
.yes:	move.l	d2,(a2)
	move.l	a2,g_DecFrames(a4)
.x:	movem.l	(sp)+,d2-d6/a2
	rts
.ticks:	move.l	g_GifDelay(a4),d0	; 1/100 s to ticks, 1 at least (as
	addq.l	#5,d0			;  browsers: 0 and 1 are fast)
	divu.w	#10,d0
	and.l	#$ffff,d0
	bne.s	.t1
	moveq	#1,d0
.t1:	rts

;--------------------------------------------------------------------
; FramesFree - the frames a0 (as g_DecFrames; 0: none) of an image d0 x
; d1 pixels, their bitmaps and masks, and the table
;--------------------------------------------------------------------
FramesFree:
	movem.l	d2-d4/a2,-(sp)
	move.l	d0,d3			; d3/d4 = the size
	move.l	d1,d4
	move.l	a0,d0
	beq.s	.x
	move.l	a0,a2
	GFX	WaitBlit
	move.l	(a2),d2
	lea	4(a2),a0
	bra.s	.e
.l:	move.l	a0,-(sp)
	move.l	fr_BitMap(a0),a0
	GFX	FreeBitMap
	move.l	(sp),a0
	move.l	fr_Mask(a0),d0
	beq.s	.nm
	move.l	d0,a0
	move.l	d3,d0
	move.l	d4,d1
	GFX	FreeRaster
.nm:	move.l	(sp)+,a0
	lea	FR_SIZEOF(a0),a0
.e:	subq.l	#1,d2
	bpl.s	.l
	move.l	a2,a1
	EXEC	FreeVec
.x:	movem.l	(sp)+,d2-d4/a2
	rts

; PicTile - the decoded image repeated to g_DecW x g_DecH (a multiple
; of its size); Out: d0 = 0 if out of memory (CCR set)
PicTile:
	movem.l	d2-d5/a2-a3,-(sp)
	move.l	g_DecW(a4),d4		; d4/d5 = the size
	move.l	g_DecH(a4),d5
	cmp.l	g_PicW(a4),d4		; (its own: the decoded one as it is)
	bne.s	.go
	cmp.l	g_PicH(a4),d5
	bne.s	.go
	moveq	#1,d0
	bra.s	.x
.go:	move.l	d4,d0
	mulu.l	d5,d0
	lsl.l	#2,d0
	jsr	PicAlloc
	beq.s	.x
	move.l	d0,a3			; a3 = the tiled image
	move.l	d0,a1
	moveq	#0,d3			; d3 = source row (y mod h)
	move.l	d5,d2			; d2 = rows to go
	bra.s	.ye
.y:	move.l	d3,d0
	mulu.l	g_PicW(a4),d0
	move.l	g_PicData(a4),a2
	lea	(a2,d0.l*4),a2
	move.l	g_PicW(a4),a0		; a0 = its width
	moveq	#0,d1			; d1 = source x (x mod w)
	move.l	d4,d0			; d0 = pixels to go
	bra.s	.xe
.x1:	move.l	(a2,d1.l*4),(a1)+
	addq.l	#1,d1
	cmp.l	a0,d1
	blo.s	.xe
	moveq	#0,d1
.xe:	subq.l	#1,d0
	bpl.s	.x1
	addq.l	#1,d3
	cmp.l	g_PicH(a4),d3
	blo.s	.ye
	moveq	#0,d3
.ye:	subq.l	#1,d2
	bpl.s	.y
	jsr	PicFree			; instead of the decoded one
	move.l	a3,g_PicData(a4)
	move.l	g_DecW(a4),g_PicW(a4)
	move.l	g_DecH(a4),g_PicH(a4)
	moveq	#1,d0
.x:	movem.l	(sp)+,d2-d5/a2-a3
	rts

; ProfRead - (profiling) the EClock now, low long; Out: d0
	IFD	PROFILE
ProfRead:
	tst.l	g_ProfHz(a4)		; timer.device: opened the first time
	bne.s	.r
	lea	TimerName(pc),a0
	moveq	#UNIT_ECLOCK,d0
	lea	g_ProfIO(a4),a1
	moveq	#0,d1
	EXEC	OpenDevice
.r:	lea	g_ProfEC(a4),a0
	move.l	g_ProfIO+IO_DEVICE(a4),a6
	jsr	_LVOReadEClock(a6)
	move.l	d0,g_ProfHz(a4)
	move.l	g_ProfEC+4(a4),d0
	rts
TimerName:	dc.b	"timer.device",0
	even

; ProfLog - log and clear the profiling slots that have ticks
ProfLog:
	movem.l	d2,-(sp)
	moveq	#0,d2
.l:	move.l	g_Prof(a4,d2.l*4),d0
	beq.s	.n
	clr.l	g_Prof(a4,d2.l*4)
	move.l	g_ProfHz(a4),d1		; milliseconds
	divu.l	#1000,d1
	divu.l	d1,d0
	move.l	d0,-(sp)
	lea	LogProfN,a0
	move.b	#'a',d1
	add.b	d2,d1
	move.b	d1,4(a0)
	move.l	(sp)+,d0
	suba.l	a1,a1
	jsr	LogEvent
.n:	addq.l	#1,d2
	cmp.l	#PROF_SLOTS,d2
	blo.s	.l
	movem.l	(sp)+,d2
	rts
	section	data,data
LogProfN:	dc.b	"prof?",0
	section	code,code
	ENDC

; Ticks - the time in ticks (1/50 s); Out: d0
Ticks:
	lea	-12(sp),sp
	move.l	sp,d1
	DOS	DateStamp
	move.l	4(sp),d0		; minutes * 3000 + ticks
	mulu.l	#3000,d0
	add.l	8(sp),d0
	lea	12(sp),sp
	rts

;--------------------------------------------------------------------
; WantedSize - the size an image is shown at: width=/height= (one of
; them keeps the aspect), never wider than the page; and is there chip
; memory for it?
; In:  d2/d3 = natural size, a5 = <img>
; Out: d4/d5 = size, d6 = 1 if it depends on the image (the layout
;      changes); d0 = 0 if it cannot be shown (CCR set); d7 changed
;--------------------------------------------------------------------
WantedSize:
	; wanted size: its style's (one of width and height keeps the
	; aspect), then max-width and max-height
	move.l	d2,d4
	move.l	d3,d5
	moveq	#0,d6			; 1 if the size depends on the image
	bsr	ImgBox
	move.l	d1,-(sp)		; (the maxima)
	move.l	d0,d7
	clr.w	d7
	swap	d7			; d7 = wanted width or 0
	and.l	#$ffff,d0		; d0 = wanted height or 0
	tst.l	d7
	beq.s	.now
	move.l	d7,d4
	tst.l	d0
	beq.s	.hfromw
	move.l	d0,d5
	bra.s	.max
.hfromw:
	moveq	#1,d6			; (the layout had no height)
	move.l	d3,d5			; h = h0 * w / w0
	mulu.l	d4,d5
	divu.l	d2,d5
	bra.s	.max
.now:	moveq	#1,d6
	tst.l	d0
	beq.s	.max
	move.l	d0,d5			; w = w0 * h / h0
	move.l	d2,d4
	mulu.l	d5,d4
	divu.l	d3,d4
.max:	move.l	(sp)+,d1
	move.l	d1,d0
	clr.w	d0
	swap	d0			; max-width
	beq.s	.mh
	cmp.l	d0,d4
	ble.s	.mh
	mulu.l	d0,d5			; h = h * maxw / w
	divu.l	d4,d5
	move.l	d0,d4
	moveq	#1,d6
.mh:	and.l	#$ffff,d1		; max-height
	beq.s	.fit
	cmp.l	d1,d5
	ble.s	.fit
	mulu.l	d1,d4			; w = w * maxh / h
	divu.l	d5,d4
	move.l	d1,d5
	moveq	#1,d6
.fit:	; never wider than the page
	jsr	GuiPageWidth
	sub.l	#16,d0
	cmp.l	d0,d4
	ble.s	.wok
	move.l	d5,d1			; h = h * maxw / w
	mulu.l	d0,d1
	divu.l	d4,d1
	move.l	d0,d4
	move.l	d1,d5
	moveq	#1,d6
.wok:	tst.l	d4
	ble	.no
	tst.l	d5
	ble	.no
	cmp.l	#4000,d5		; sanity
	bhi	.no
	bra	ChipFor			; chip memory for the copy?
.no:	moveq	#0,d0
	rts

;--------------------------------------------------------------------
; ImgBox - the size <img> a5 is to be shown at as its style says
; (width=, height=, CSS): in pixels, 0 if not given (or a percent
; height; a percent width is of the width the layout noted:
; ImgNoteBasis, 0 before).
; The page's icon (in <head>, FavAdd) is FAV_SIZE square, whatever the
; page's CSS says of img (img { height: auto } made it 48x48)
; Out: d0 = width << 16 | height, d1 = max-width << 16 | max-height
;--------------------------------------------------------------------
ImgBox:
	move.l	n_Parent(a5),d0
	beq.s	.css
	move.l	d0,a0
	cmp.w	#TAG_HEAD,n_Tag(a0)
	bne.s	.css
	move.l	#FAV_SIZE<<16|FAV_SIZE,d0
	moveq	#0,d1
	rts
.css:	movem.l	d2-d3/a2,-(sp)
	lea	-STYLE_SIZEOF(sp),sp
	move.l	a5,a0
	move.l	sp,a2
	jsr	ElemStyle
	beq.s	.attr
	move.l	a5,a0			; d3 = what percent widths are of
	lea	AtLayW,a1
	jsr	DomGetAttr
	tst.l	d0
	beq.s	.nb
	move.l	d0,a0
	jsr	ParseDec
.nb:	move.l	d0,d3
	move.l	st_MaxW(sp),d0		; (st_MaxW, st_MaxH)
	bsr.s	.pos
	move.l	d0,d2
	move.l	st_Width(sp),d0		; (st_Width, st_Height)
	bsr.s	.pos
	move.l	d2,d1
	bra.s	.x
.attr:	move.l	a5,a0			; (too deep) width=, height=
	lea	AnWidth(pc),a1
	bsr	PxAttr
	move.l	d0,d2
	swap	d2
	move.l	a5,a0
	lea	AnHeight(pc),a1
	bsr	PxAttr
	move.w	d0,d2
	move.l	d2,d0
	moveq	#0,d1
.x:	lea	STYLE_SIZEOF(sp),sp
	movem.l	(sp)+,d2-d3/a2
	rts
.pos:	tst.w	d0			; a percent height: 0
	bpl.s	.p1
	clr.w	d0
.p1:	swap	d0
	tst.w	d0			; a percent width: of d3
	bpl.s	.p2
	moveq	#0,d1
	sub.w	d0,d1
	mulu.l	d3,d1
	divu.l	#100,d1
	cmp.l	#$7fff,d1
	bls.s	.p3
	move.w	#$7fff,d1
.p3:	move.w	d1,d0
.p2:	swap	d0
	rts

;--------------------------------------------------------------------
; ImgNoteBasis - (LayoutReplaced) note on <img> a0 the width d0 its
; percent width and max-width are of (its container's), for ImgBox: the
; size it is fetched and decoded at (an attribute of its own, AtLayW)
;--------------------------------------------------------------------
ImgNoteBasis:
	movem.l	d2/a2,-(sp)
	move.l	d0,d2
	move.l	a0,a2
	move.l	n_Data(a2),d0		; noted before: the same buffer
.l:	beq.s	.new
	move.l	d0,a0
	cmp.l	#AtLayW,at_Name(a0)
	beq.s	.set
	move.l	at_Next(a0),d0
	bra.s	.l
.new:	moveq	#12,d0			; (FmtDec's)
	jsr	PageAlloc
	beq.s	.x
	move.l	d0,-(sp)
	move.l	a2,a0
	lea	AtLayW,a1
	jsr	DomAddAttr
	movem.l	(sp)+,a0
	beq.s	.x
	bra.s	.fmt
.set:	move.l	at_Value(a0),a0
.fmt:	move.l	d2,d0
	jsr	FmtDec
.x:	movem.l	(sp)+,d2/a2
	rts

;--------------------------------------------------------------------
; AddImage - give <img> a5 its image
; In:  d7 = bitmap, a0 = its mask plane or 0, d4/d5 = size, d6 = 1 if
;      the layout changes
; Out: d0 = 1, or 0 if out of memory (bitmap and mask freed) (CCR set)
;--------------------------------------------------------------------
AddImage:
	move.l	a0,-(sp)
	moveq	#IMG_SIZEOF,d0
	jsr	PageAlloc
	movem.l	(sp)+,a1
	beq.s	.nomem
	move.l	d0,a0
	move.l	d7,im_BitMap(a0)
	move.l	a1,im_Mask(a0)
	move.w	d4,im_W(a0)
	move.w	d5,im_H(a0)
	clr.l	im_Frames(a0)		; (DecodeOwn: an animation's)
	clr.l	im_Cur(a0)
	clr.l	im_Due(a0)
	clr.l	im_Done(a0)
	move.l	g_ImgList(a4),im_Next(a0)	; for ImagesFree
	move.l	a0,g_ImgList(a4)
	move.l	a0,n_Data2(a5)
	tst.l	d6
	beq.s	.ok
	moveq	#1,d0			; its size changes the layout
	move.l	d0,g_ImgRelayout(a4)
.ok:	move.l	d4,d0			; (for tests: "imgsize W*1000+H")
	mulu.l	#1000,d0
	add.l	d5,d0
	lea	LogImgSize(pc),a0
	suba.l	a1,a1
	jsr	LogEvent
	moveq	#1,d0
	rts
.nomem:	move.l	g_DecFrames(a4),d0	; an animation's frames: all of them
	beq.s	.nf			; (the first too)
	clr.l	g_DecFrames(a4)
	move.l	d0,a0
	move.l	d4,d0
	move.l	d5,d1
	bsr	FramesFree
	moveq	#0,d0
	rts
.nf:	move.l	a1,d0
	beq.s	.nm
	move.l	d0,a0
	move.l	d4,d0
	move.l	d5,d1
	GFX	FreeRaster
.nm:	GFX	WaitBlit
	move.l	d7,a0
	GFX	FreeBitMap
	moveq	#0,d0
	rts

;--------------------------------------------------------------------
; Decode - make the image of <img> a5 from TmpName
; Out: d0 = 1 on success
;--------------------------------------------------------------------
Decode:
	movem.l	d2-d7/a2-a3,-(sp)
	move.l	g_DataTypesBase(a4),d0
	beq	.fail
	move.l	g_Screen(a4),DtTagScr+4
	lea	DecodeWork(pc),a0
	bsr	BgRun
	move.l	d0,a3			; a3 = datatype object
	tst.l	d0
	beq	.fail
	; the bitmap and its size
	clr.l	g_DtBmhd(a4)
	clr.l	g_DtBitMap(a4)
	clr.l	g_DtDestBM(a4)
	lea	g_DtBmhd(a4),a0		; where GetDTAttrs stores the values
	move.l	a0,DtGetTags+4
	lea	g_DtBitMap(a4),a0
	move.l	a0,DtGetTags+12
	lea	g_DtDestBM(a4),a0
	move.l	a0,DtGetTags+20
	move.l	a3,a0
	lea	DtGetTags,a2
	move.l	g_DataTypesBase(a4),a6
	jsr	_LVOGetDTAttrsA(a6)
	move.l	g_DtDestBM(a4),d0	; v43: the remapped bitmap
	bne.s	.bm
	move.l	g_DtBitMap(a4),d0
	beq	.dispose
.bm:	move.l	d0,a2			; a2 = source bitmap
	move.l	g_DtBmhd(a4),d0
	beq	.dispose
	move.l	d0,a0
	moveq	#0,d2
	move.w	bmh_Width(a0),d2	; natural size
	moveq	#0,d3
	move.w	bmh_Height(a0),d3
	tst.l	d2
	beq	.dispose
	tst.l	d3
	beq	.dispose
	bsr	WantedSize
	beq	.dispose
	; our bitmap, like the screen's
	move.l	g_Screen(a4),a0
	lea	sc_RastPort(a0),a0
	move.l	rp_BitMap(a0),a0
	moveq	#BMA_DEPTH,d1
	move.l	a0,-(sp)
	GFX	GetBitMapAttr
	move.l	(sp)+,a0		; friend
	move.l	d0,d1			; (depth)
	movem.l	d2-d3,-(sp)
	move.l	d1,d2
	move.l	d4,d0
	move.l	d5,d1
	moveq	#MY_BMF_CLEAR,d3
	GFX	AllocBitMap
	movem.l	(sp)+,d2-d3
	move.l	d0,d7			; d7 = our bitmap
	beq	.dispose
	cmp.l	d2,d4			; same size: copy, else scale
	bne.s	.scale
	cmp.l	d3,d5
	bne.s	.scale
	move.l	a2,a0
	moveq	#0,d0
	moveq	#0,d1
	move.l	d7,a1
	movem.l	d2-d7/a2,-(sp)
	moveq	#0,d2
	moveq	#0,d3
	move.l	#$c0,d6
	moveq	#-1,d7
	suba.l	a2,a2
	GFX	BltBitMap
	movem.l	(sp)+,d2-d7/a2
	bra.s	.made
.scale:	lea	g_Bsa(a4),a0
	moveq	#bsa_SIZEOF/2-1,d0
.cb:	clr.w	(a0)+
	dbf	d0,.cb
	lea	g_Bsa(a4),a0
	move.w	d2,bsa_SrcWidth(a0)
	move.w	d3,bsa_SrcHeight(a0)
	move.w	d2,bsa_XSrcFactor(a0)	; factors: dest / src, kept below
	move.w	d3,bsa_YSrcFactor(a0)	; 16384 by halving both
	move.w	d4,bsa_XDestFactor(a0)
	move.w	d5,bsa_YDestFactor(a0)
	move.l	a2,bsa_SrcBitMap(a0)
	move.l	d7,bsa_DestBitMap(a0)
	GFX	BitMapScale
.made:	GFX	WaitBlit
	suba.l	a0,a0			; (no mask)
	bsr	AddImage
	move.l	d0,d2			; d2 = the result
	bra.s	.disp
.dispose:
	moveq	#0,d2
.disp:	move.l	a3,a0
	move.l	g_DataTypesBase(a4),a6
	jsr	_LVODisposeDTObject(a6)
	move.l	d2,d0
	bra.s	.x
.fail:	moveq	#0,d0
.x:	movem.l	(sp)+,d2-d7/a2-a3
	rts

; PxAttr - a pixel attribute (width/height, not percent)
; In: a0 = element, a1 = name; Out: d0 = value or 0
PxAttr:
	jsr	DomGetAttr
	tst.l	d0
	beq.s	.x
	move.l	d0,a0
	jsr	ParseDec
	tst.l	d1
	beq.s	.no
	cmp.b	#'%',(a0)
	beq.s	.no
	cmp.l	#4000,d0
	bls.s	.x
.no:	moveq	#0,d0
.x:	rts

;--------------------------------------------------------------------
; ImagesFree - free the bitmaps of the page's images (page change)
;--------------------------------------------------------------------
ImagesFree:
	clr.l	g_BgList(a4)		; (their records are in the page)
	clr.l	g_PageBgRec(a4)
	clr.l	g_ImgCount(a4)
	clr.l	g_ImgNext(a4)
	move.l	g_ImgList(a4),a0
	clr.l	g_ImgList(a4)
; ImgListFree - free the bitmaps of the ImageInfos in list a0 (a page
; kept for Back: keep.s)
ImgListFree:
	move.l	a2,-(sp)
	move.l	a0,a2
	GFX	WaitBlit
.l:	move.l	a2,d0
	beq.s	.x
	bsr	FavForget
	move.l	im_Frames(a2),d0	; an animation: its frames
	beq.s	.one
	move.l	d0,a0
	moveq	#0,d0
	move.w	im_W(a2),d0
	moveq	#0,d1
	move.w	im_H(a2),d1
	bsr	FramesFree
	bra.s	.nm
.one:	move.l	im_BitMap(a2),a0
	GFX	FreeBitMap
	move.l	im_Mask(a2),d0
	beq.s	.nm
	move.l	d0,a0
	moveq	#0,d0
	move.w	im_W(a2),d0
	moveq	#0,d1
	move.w	im_H(a2),d1
	GFX	FreeRaster
.nm:	move.l	im_Next(a2),a2
	bra.s	.l
.x:	move.l	(sp)+,a2
	rts

;--------------------------------------------------------------------
; ImagePaint - draw the image of a run, if it is loaded
; In:  a0 = run, a1 = RastPort, d2/d3 = window x/y of the run,
;      d4 = first visible window line, d5 = last visible window line
; Out: d0 = 1 if drawn
;--------------------------------------------------------------------
ImagePaint:
	movem.l	d2-d7/a2-a3,-(sp)
	move.l	ru_Text(a0),a2		; <img>
	move.l	n_Data2(a2),d0
	beq.s	.no
	move.l	d0,a2			; ImageInfo
	move.l	a1,a3
	moveq	#0,d1			; source y: skip lines above the view
	move.l	d4,d0
	sub.l	d3,d0
	ble.s	.top
	move.l	d0,d1
	move.l	d4,d3
.top:	moveq	#0,d0
	move.w	im_H(a2),d0		; height to draw
	sub.l	d1,d0
	move.l	d3,d6
	add.l	d0,d6			; past the bottom of the view?
	subq.l	#1,d6
	cmp.l	d5,d6
	ble.s	.h
	move.l	d5,d6
.h:	sub.l	d3,d6
	addq.l	#1,d6			; d6 = lines
	ble.s	.no
	move.l	im_BitMap(a2),a0
	moveq	#0,d0			; source x
	move.l	a3,a1
	moveq	#0,d4
	move.w	im_W(a2),d4		; width
	move.l	d6,d5			; height
	move.l	im_Mask(a2),d6
	bne.s	.mask
	move.l	#$c0,d6
	GFX	BltBitMapRastPort
	moveq	#1,d0
	bra.s	.x
.mask:	move.l	d6,a2			; transparent parts: through a mask
	move.l	#$e0,d6
	GFX	BltMaskBitMapRastPort
	moveq	#1,d0
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,d2-d7/a2-a3
	rts

	section	data,data
DecTags:	dc.l	NP_Entry,DecodeChild
	dc.l	NP_Name,DecName
	dc.l	NP_StackSize,32768
	dc.l	NP_Priority,-1
	dc.l	TAG_DONE
DecName:	dc.b	"Velox image decoder",0
	even
DtTags:
	dc.l	DTA_GroupID,GID_PICTURE
	dc.l	PDTA_Remap,1
DtTagScr:
	dc.l	PDTA_Screen,0
	dc.l	PDTA_DestMode,PMODE_V43
	dc.l	TAG_DONE
DtGetTags:
	dc.l	PDTA_BitMapHeader,0		; pointers filled in below
	dc.l	PDTA_BitMap,0
	dc.l	PDTA_DestBitMap,0
	dc.l	TAG_DONE
	section	code,code

;--------------------------------------------------------------------
; InlineIs - is <img> a5 an image in the page itself: an <svg>, or an
; <img> with a data: URL?
; Out: d0 = 1 an <svg>, 2 a data: URL (a0 = after its "data:"), 0
;      neither (CCR set)
;--------------------------------------------------------------------
InlineIs:
	moveq	#1,d0
	cmp.w	#TAG_SVG,n_Tag(a5)
	beq.s	.x
	move.l	a5,a0
	bsr	ImgSrc
	beq.s	.x
	move.l	d0,a0
	lea	SData(pc),a1
	jsr	StrIPrefix
	beq.s	.x
	moveq	#2,d0
.x:	tst.l	d0
	rts

;--------------------------------------------------------------------
; ImgFromPage - (InlineBody) is <img> a5's URL (g_ImgUrl) the file the
; page is (an image shown as a page: nav.s ImagePage kept it in
; g_Download, its URL's hash in g_DlHash)?  Then a copy of it into
; g_Resp+r_Body: not fetched again.
; Out: d0 = 1 if so (CCR set)
;--------------------------------------------------------------------
ImgFromPage:
	tst.l	g_DlHash(a4)
	beq.s	.no
	tst.l	g_Download+buf_Len(a4)
	beq.s	.no
	lea	g_ImgUrl(a4),a0
	jsr	UrlHash
	cmp.l	g_DlHash(a4),d0
	bne.s	.no
	lea	g_Resp+r_Body(a4),a0
	jsr	BufClear
	lea	g_Resp+r_Body(a4),a0
	move.l	g_Download+buf_Data(a4),a1
	move.l	g_Download+buf_Len(a4),d0
	jsr	BufAppend
	tst.l	d0
	beq.s	.no
	moveq	#1,d0
	rts
.no:	moveq	#0,d0
	rts

;--------------------------------------------------------------------
; InlineBody - the file of an image in the page (InlineIs) into
; g_Resp+r_Body: an <svg>'s markup (its attributes, its text colour as
; color= for currentColor, its content), a data: URL's data (base64 or
; %-encoded)
; Out: d0 = 1 if a5 is one (CCR set)
;--------------------------------------------------------------------
InlineBody:
	movem.l	d2-d3/a2-a3,-(sp)
	bsr	ImgFromPage		; (the page's own file)
	bne	.x
	bsr	InlineIs
	beq	.x
	move.l	a0,a2			; (a2 = the data: URL)
	move.l	d0,d2
	lea	g_Resp+r_Body(a4),a0
	jsr	BufClear
	cmp.l	#1,d2
	bne	.data
	lea	g_Resp+r_Body(a4),a0	; "<svg" and its attributes
	lea	SSvgOpen(pc),a1
	jsr	BufAppendStr
	move.l	n_Data(a5),a3
.at:	move.l	a3,d0
	beq.s	.col
	moveq	#'"',d3			; (quoted with ', if " is in it)
	move.l	at_Value(a3),a0
.q:	move.b	(a0)+,d0
	beq.s	.qd
	cmp.b	#'"',d0
	bne.s	.q
	moveq	#39,d3
.qd:	moveq	#' ',d0
	bsr	.byte
	lea	g_Resp+r_Body(a4),a0
	move.l	at_Name(a3),a1
	jsr	BufAppendStr
	moveq	#'=',d0
	bsr	.byte
	move.l	d3,d0
	bsr	.byte
	lea	g_Resp+r_Body(a4),a0
	move.l	at_Value(a3),a1
	jsr	BufAppendStr
	move.l	d3,d0
	bsr	.byte
	move.l	at_Next(a3),a3
	bra.s	.at
.col:	lea	-STYLE_SIZEOF(sp),sp	; color="#rrggbb": its text's
	move.l	a5,a0
	move.l	sp,a2
	jsr	ElemStyle
	move.l	st_Color(sp),d3
	tst.l	d0
	bne.s	.c1
	moveq	#0,d3
.c1:	lea	STYLE_SIZEOF(sp),sp
	lea	g_Resp+r_Body(a4),a0
	lea	SColor(pc),a1
	jsr	BufAppendStr
	lea	-12(sp),sp
	move.l	sp,a0
	move.l	d3,d0
	lsl.l	#8,d0
	jsr	Hex8
	move.b	#'"',6(sp)
	move.b	#'>',7(sp)
	clr.b	8(sp)
	lea	g_Resp+r_Body(a4),a0
	move.l	sp,a1
	jsr	BufAppendStr
	lea	12(sp),sp
	move.l	n_First(a5),a3		; its content (raw text)
.tx:	move.l	a3,d0
	beq.s	.end
	cmp.b	#DN_TEXT,n_Type(a3)
	bne.s	.tn
	lea	g_Resp+r_Body(a4),a0
	move.l	n_Data(a3),a1
	move.l	n_Data2(a3),d0
	jsr	BufAppend
.tn:	move.l	n_Next(a3),a3
	bra.s	.tx
.end:	bsr	SpriteRefs		; (what its <use>s name elsewhere)
	lea	g_Resp+r_Body(a4),a0
	lea	SSvgClose(pc),a1
	jsr	BufAppendStr
	bra.s	.y
.data:	move.l	a2,a0
	bsr	DataBody
.y:	moveq	#1,d0
.x:	movem.l	(sp)+,d2-d3/a2-a3
	rts
.byte:	lea	g_Resp+r_Body(a4),a0	; (byte d0 appended)
	jmp	BufAppendByte

; SpriteRefs - (InlineBody, an <svg>'s markup in g_Resp+r_Body) each
; href="#id" (16 at most) it does not define: that element, from the
; page's other <svg>s (a sprite sheet of <symbol>s), appended in a
; <defs>
SpriteRefs:
	movem.l	d2-d7/a2-a3,-(sp)
	moveq	#0,d7			; d7 = where (an offset: the buffer
	moveq	#16,d6			;  moves), d6 = how many more
.l:	move.l	g_Resp+r_Body+buf_Data(a4),a2
	move.l	g_Resp+r_Body+buf_Len(a4),d5
	lea	(a2,d5.l),a3		; a3 = the end
	add.l	d7,a2
.f:	lea	7(a2),a0		; 'href="#'
	cmp.l	a3,a0
	bhs	.x
	cmp.b	#'h',(a2)+
	bne.s	.f
	cmp.b	#'r',(a2)
	bne.s	.f
	cmp.b	#'e',1(a2)
	bne.s	.f
	cmp.b	#'f',2(a2)
	bne.s	.f
	cmp.b	#'=',3(a2)
	bne.s	.f
	cmp.b	#'#',5(a2)
	bne.s	.f
	move.b	4(a2),d2		; (its quote)
	lea	6(a2),a2		; a2 = the id: to the quote
	move.l	a2,a0
.e:	cmp.l	a3,a0
	bhs	.x
	cmp.b	(a0)+,d2
	bne.s	.e
	move.l	a0,d3
	subq.l	#1,d3
	sub.l	a2,d3			; d3 = its length
	move.l	a0,d7			; (on from there)
	sub.l	g_Resp+r_Body+buf_Data(a4),d7
	tst.l	d3
	beq.s	.l
	move.l	g_Resp+r_Body+buf_Data(a4),a0	; defined here (or added
	move.l	d5,d0				;  already)?
	move.l	a2,a1
	move.l	d3,d1
	jsr	SvgFindId
	bne.s	.l
	move.l	a2,a1			; in another <svg> of the page?
	move.l	d3,d1
	bsr	SpriteFind		; a0 = its markup, d0 = its length
	beq.s	.l
	move.l	a0,a3
	move.l	d0,d4
	lea	g_Resp+r_Body(a4),a0	; "<defs>" it "</defs>"
	lea	SDefs(pc),a1
	jsr	BufAppendStr
	lea	g_Resp+r_Body(a4),a0
	move.l	a3,a1
	move.l	d4,d0
	jsr	BufAppend
	lea	g_Resp+r_Body(a4),a0
	lea	SDefsE(pc),a1
	jsr	BufAppendStr
	subq.l	#1,d6
	bne	.l
.x:	movem.l	(sp)+,d2-d7/a2-a3
	rts

; SpriteFind - (SpriteRefs) the element of id a1 (d1 bytes) in the
; page's <svg>s other than a5
; Out: a0 = its markup, d0 = its length (0: none; CCR set)
SpriteFind:
	movem.l	d2-d3/a2-a3,-(sp)
	move.l	a1,a3			; a3/d3 = the id
	move.l	d1,d3
	move.l	g_Doc(a4),d0
	beq.s	.no
	move.l	d0,a2
.n:	move.l	n_First(a2),d0		; the next node
	bne.s	.go
.up:	move.l	n_Next(a2),d0
	bne.s	.go
	move.l	n_Parent(a2),d0
	beq.s	.no
	move.l	d0,a2
	bra.s	.up
.go:	move.l	d0,a2
	cmp.b	#DN_ELEMENT,n_Type(a2)
	bne.s	.n
	cmp.w	#TAG_SVG,n_Tag(a2)
	bne.s	.n
	cmp.l	a5,a2
	beq.s	.up			; (not its own; not into an <svg>)
	move.l	n_First(a2),d0		; its markup
	beq.s	.up
	move.l	d0,a0
	cmp.b	#DN_TEXT,n_Type(a0)
	bne.s	.up
	move.l	n_Data2(a0),d0
	move.l	n_Data(a0),a0
	move.l	a3,a1
	move.l	d3,d1
	jsr	SvgFindId
	beq.s	.up
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,d2-d3/a2-a3
	tst.l	d0
	rts

SDefs:	dc.b	"<defs>",0
SDefsE:	dc.b	"</defs>",0
	even

; DataBody - a data: URL's data (a0: after "data:"; [type][;base64],
; data) appended to g_Resp+r_Body
DataBody:
	movem.l	a2-a3,-(sp)
	move.l	a0,a2
.dc:	move.b	(a0)+,d0
	beq.s	.x			; (no ',': no data)
	cmp.b	#',',d0
	bne.s	.dc
	move.l	a0,a3			; a3 = the data
	move.l	a2,a0			; ";base64" before it?
.b:	cmp.l	a3,a0
	bhs.s	.pct
	lea	SB64(pc),a1
	jsr	StrIPrefix
	bne.s	.b64
	addq.l	#1,a0
	bra.s	.b
.b64:	move.l	a3,a0
	bsr	B64Body
	bra.s	.x
.pct:	move.l	a3,a0
	bsr	PctBody
.x:	movem.l	(sp)+,a2-a3
	rts

; B64Body - (InlineBody) base64 text a0 (to its NUL) decoded, appended
; to g_Resp+r_Body (other characters passed over)
B64Body:
	movem.l	d2-d3/a2,-(sp)
	move.l	a0,a2
	moveq	#0,d2			; d2 = bits, d3 = how many
	moveq	#0,d3
.l:	move.b	(a2)+,d0
	beq.s	.x
	moveq	#62,d1			; the digit's value
	cmp.b	#'+',d0
	beq.s	.v
	cmp.b	#'-',d0
	beq.s	.v
	moveq	#63,d1
	cmp.b	#'/',d0
	beq.s	.v
	cmp.b	#'_',d0
	beq.s	.v
	moveq	#0,d1
	move.b	d0,d1
	sub.b	#'A',d1
	cmp.b	#25,d1
	bls.s	.v
	add.b	#'A'-'a'+26,d1
	cmp.b	#26,d1
	blo.s	.l
	cmp.b	#51,d1
	bls.s	.v
	add.b	#'a'-'0'-26+52,d1
	cmp.b	#52,d1
	blo.s	.l
	cmp.b	#61,d1
	bhi.s	.l
.v:	lsl.l	#6,d2
	or.b	d1,d2
	addq.l	#6,d3
	cmp.l	#8,d3
	blo.s	.l
	subq.l	#8,d3
	move.l	d2,d0
	lsr.l	d3,d0
	lea	g_Resp+r_Body(a4),a0
	jsr	BufAppendByte
	bra.s	.l
.x:	movem.l	(sp)+,d2-d3/a2
	rts

; PctBody - (InlineBody) text a0 (to its NUL) with %xx decoded, appended
; to g_Resp+r_Body
PctBody:
	movem.l	d2/a2,-(sp)
	move.l	a0,a2
.l:	move.b	(a2)+,d0
	beq.s	.x
	cmp.b	#'%',d0
	bne.s	.put
	move.b	(a2),d0			; two hex digits
	bsr.s	.hex
	bmi.s	.pc
	move.l	d0,d2
	move.b	1(a2),d0
	bsr.s	.hex
	bmi.s	.pc
	lsl.b	#4,d2
	or.b	d2,d0
	addq.l	#2,a2
	bra.s	.put
.pc:	moveq	#'%',d0			; (not: as it is)
.put:	lea	g_Resp+r_Body(a4),a0
	jsr	BufAppendByte
	bra.s	.l
.x:	movem.l	(sp)+,d2/a2
	rts
.hex:	and.l	#$ff,d0			; d0 = its value, or -1 (CCR: from d0)
	sub.b	#'0',d0
	cmp.b	#9,d0
	bls.s	.h
	or.b	#$20,d0
	sub.b	#'a'-'0',d0
	cmp.b	#5,d0
	bhi.s	.hn
	add.b	#10,d0
.h:	tst.l	d0
	rts
.hn:	moveq	#-1,d0
	rts

SData:		dc.b	"data:",0
SB64:		dc.b	";base64",0
SInline:	dc.b	"inline:",0
SSvgOpen:	dc.b	"<svg",0
SColor:		dc.b	" color=",34,"#",0
SSvgClose:	dc.b	"</svg>",0
	even

;--------------------------------------------------------------------
; The page's icon (the tab strip shows it): an <img> that FavAdd puts in
; the <head>, loaded with the page's images (so the disk cache keeps
; it as shown, FAV_SIZE square); the tab's record points to its
; ImageInfo (tb_Fav), until that is freed (FavForget)
;--------------------------------------------------------------------
FAV_SIZE	equ	16

; FavAdd - (ImagesStart) the icon's <img> in the <head> of an http(s)
; page, once: its src the first <link rel="icon">'s (or "shortcut
; icon"), else /favicon.ico
FavAdd:
	movem.l	d2/a2-a3,-(sp)
	lea	g_PageUrl(a4),a0
	lea	SHttp(pc),a1
	jsr	StrIPrefix
	beq	.x
	bsr	FavHead
	beq	.x
	move.l	d0,a3			; a3 = <head>
	move.l	n_First(a3),a2		; there already?  Its <link rel=icon>?
	moveq	#0,d2			; d2 = the href
.l:	move.l	a2,d0
	beq.s	.e
	cmp.b	#DN_ELEMENT,n_Type(a2)
	bne.s	.n
	cmp.w	#TAG_IMG,n_Tag(a2)
	beq	.x
	cmp.w	#TAG_LINK,n_Tag(a2)
	bne.s	.n
	tst.l	d2
	bne.s	.n
	move.l	a2,a0
	lea	SRel(pc),a1
	jsr	DomGetAttr
	tst.l	d0
	beq.s	.n
	move.l	d0,a0
	bsr	IconWord
	beq.s	.n
	move.l	a2,a0
	lea	SHref(pc),a1
	jsr	DomGetAttr
	move.l	d0,d2
.n:	move.l	n_Next(a2),a2
	bra.s	.l
.e:	tst.l	d2			; none: /favicon.ico (a copy in the page)
	bne.s	.mk
	moveq	#SFavEnd-SFav,d0
	jsr	PageAlloc
	move.l	d0,d2
	beq.s	.x
	lea	SFav(pc),a0
	move.l	d0,a1
	jsr	StrCopy
.mk:	moveq	#DN_ELEMENT,d0
	moveq	#TAG_IMG,d1
	jsr	DomNewNode
	tst.l	d0
	beq.s	.x
	move.l	d0,a2
	move.l	a2,a0
	lea	AtSrc,a1
	move.l	d2,d0
	jsr	DomAddAttr
	tst.l	d0
	beq.s	.x
	lea	AtWidth,a1
	bsr	.size
	beq.s	.x
	lea	AtHeight,a1
	bsr	.size
	beq.s	.x
	move.l	a3,a0
	move.l	a2,a1
	jsr	DomAppend
.x:	movem.l	(sp)+,d2/a2-a3
	rts
.size:	move.l	a1,-(sp)		; attribute a1 = FAV_SIZE (a copy
	moveq	#4,d0			;  in the page)
	jsr	PageAlloc
	move.l	(sp)+,a1
	tst.l	d0
	beq.s	.sx
	move.l	d0,a0
	move.b	#'0'+FAV_SIZE/10,(a0)
	move.b	#'0'+FAV_SIZE//10,1(a0)
	clr.b	2(a0)
	move.l	a2,a0
	jsr	DomAddAttr
.sx:	tst.l	d0
	rts

; IconWord - is "icon" a word of rel value a0 (case blind)?
; Out: d0 = 1 if so (CCR set)
IconWord:
.l:	move.b	(a0),d0			; a word's start
	beq.s	.no
	cmp.b	#' ',d0
	bhi.s	.w
	addq.l	#1,a0
	bra.s	.l
.w:	lea	SIcon(pc),a1
	jsr	StrIPrefix
	beq.s	.s
	move.b	(a0),d0			; (and its end)
	cmp.b	#' ',d0
	bls.s	.y
.s:	move.b	(a0),d0			; to the next word
	beq.s	.no
	cmp.b	#' ',d0
	bls.s	.l
	addq.l	#1,a0
	bra.s	.s
.y:	moveq	#1,d0
	rts
.no:	moveq	#0,d0
	rts

; FavHead - the page's <head> (in <html>)  Out: d0 = it or 0 (CCR set)
FavHead:
	move.l	g_Doc(a4),d0
	beq.s	.x
	moveq	#TAG_HTML,d1
	bsr.s	.child
	beq.s	.x
	moveq	#TAG_HEAD,d1
.child:	move.l	d0,a0			; d0 = element d1 in d0 (or 0)
	move.l	n_First(a0),d0
.c:	beq.s	.x
	move.l	d0,a0
	cmp.b	#DN_ELEMENT,n_Type(a0)
	bne.s	.cn
	cmp.w	n_Tag(a0),d1
	beq.s	.y
.cn:	move.l	n_Next(a0),d0
	bra.s	.c
.y:	move.l	a0,d0
.x:	rts

; FavSync - the record of the tab in G points to its page's icon, if it
; has come
FavSync:
	move.l	a2,-(sp)
	sub.l	a2,a2
	bsr	FavHead
	beq.s	.set
	move.l	d0,a0			; its <img>, loaded?
	move.l	n_First(a0),d0
.l:	beq.s	.set
	move.l	d0,a0
	cmp.b	#DN_ELEMENT,n_Type(a0)
	bne.s	.n
	cmp.w	#TAG_IMG,n_Tag(a0)
	bne.s	.n
	move.l	n_Data2(a0),a2
	bra.s	.set
.n:	move.l	n_Next(a0),d0
	bra.s	.l
.set:	move.l	g_TabIn(a4),d0
	jsr	TabRec
	cmp.l	tb_Fav(a0),a2
	beq.s	.x
	move.l	a2,tb_Fav(a0)
	beq.s	.x
	moveq	#0,d0			; (for tests: "favicon WxH" when it
	move.w	im_W(a2),d0		;  comes, W*1000+H)
	mulu.w	#1000,d0
	add.w	im_H(a2),d0
	lea	LogFavicon(pc),a0
	suba.l	a1,a1
	jsr	LogEvent
.x:	move.l	(sp)+,a2
	rts

; FavForget - (ImgListFree) ImageInfo a2 freed: no tab shows it
FavForget:
	moveq	#TAB_MAX-1,d1
	lea	g_Tabs(a4),a0
.l:	cmp.l	tb_Fav(a0),a2
	bne.s	.n
	clr.l	tb_Fav(a0)
.n:	lea	TB_SIZEOF(a0),a0
	dbf	d1,.l
	rts

SHttp:	dc.b	"http",0
LogFavicon:	dc.b	"favicon",0
SRel:	dc.b	"rel",0
SHref:	dc.b	"href",0
SIcon:	dc.b	"icon",0
SFav:	dc.b	"/favicon.ico",0
SFavEnd:
	even
