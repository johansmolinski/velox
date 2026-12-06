;
; ctx.s - the context menu: the right button on the page shows what can
; be done with what is under the pointer (a link, a picture, a
; background picture) and with the page, in a window of its own.
;
; The window's RMBTRAP is on while the pointer is over the page
; (CtxTrap, from OnHover): there the right button comes as a message
; (CtxOpen); over the toolbar, the tab strip or the title bar it shows
; the menu bar as always.  The menu's window is not activated (as the
; address field's list): the main window keeps getting the pointer's
; moves, the right button and the keys, and gives them to the menu
; (CtxMain).  The right button released on a line after the pointer
; moved does that line; released where it was pressed (the menu opens
; beside the pointer, never under it), the menu stays open for a click
; (either button; the left one
; on the menu's window activates it, the click comes to it).  Up, Down,
; Return and Esc work too; a click elsewhere closes it.  What it is for
; is kept as URLs when it opens (g_CtxLink ..., and the link's text for
; a bookmark): the page may change meanwhile.  A new line under the
; pointer repaints only it and the one before, each pixel once
; (DrawLine): repainting the menu made it flicker.
;

	include	"velox.i"
	include	"intuition/intuitionbase.i"

	xdef	CtxTrap,CtxOpen,CtxEvent,CtxClose,CtxMain

RAW_UP		equ	$4c
RAW_DOWN	equ	$4d
RAW_ENTER	equ	$43
RAW_RETURN	equ	$44
RAW_ESC		equ	$45
	xref	LinkAt,LinkTarget,ResolveTo,ImgSrc,FormIsControl,GetPen
	xref	TabNew,NavGo,NavBack,NavForward,NavReload,ViewSource
	xref	SaveUrl,SavePage,ClipUrl,CopyPageAddr,DropHide
	xref	RunCount,LogEvent,StrCopyN,StrIPrefix
	xref	BookmarkTo,FindStart,WalkText

; what a line does (g_CtxAct); 0: a line between groups
CX_SEP		equ	0
CX_LINKTAB	equ	1
CX_LINKSAVE	equ	2
CX_LINKCOPY	equ	3
CX_IMGVIEW	equ	4
CX_IMGTAB	equ	5
CX_IMGSAVE	equ	6
CX_IMGCOPY	equ	7
CX_BGTAB	equ	8
CX_BACK		equ	9
CX_FWD		equ	10
CX_RELOAD	equ	11
CX_PAGESAVE	equ	12
CX_PAGECOPY	equ	13
CX_SOURCE	equ	14
CX_LINKBM	equ	15
CX_FIND		equ	16

SEP_H		equ	6		; a line between groups: its height
CTX_SLACK	equ	4		; pixels the pointer may move meanwhile

	section	code,code

;--------------------------------------------------------------------
; CtxTrap - (a mouse move at d5/d6, window) the right button is the
; context menu's over the page, the menu bar's elsewhere: RMBTRAP
;--------------------------------------------------------------------
CtxTrap:
	bsr	OnPage
	cmp.l	g_CtxTrap(a4),d0
	beq.s	.x
	move.l	d0,g_CtxTrap(a4)
	move.l	g_Window(a4),d1
	beq.s	.x
	move.l	d1,a0
	tst.l	d0
	beq.s	.off
	or.l	#WFLG_RMBTRAP,wd_Flags(a0)	; (one instruction: Intuition
	rts					;  sees it before or after)
.off:	and.l	#~WFLG_RMBTRAP,wd_Flags(a0)
.x:	rts

; OnPage - is d5/d6 (window) on the page view in G?
; Out: d0 = 1 if so (d1 changed)
OnPage:
	move.l	d5,d0
	sub.l	g_PageX(a4),d0
	bmi.s	.no
	cmp.l	g_PageW(a4),d0
	bge.s	.no
	move.l	d6,d0
	sub.l	g_PageY(a4),d0
	bmi.s	.no
	cmp.l	g_PageH(a4),d0
	bge.s	.no
	moveq	#1,d0
	rts
.no:	moveq	#0,d0
	rts

;--------------------------------------------------------------------
; CtxOpen - (the right button down at d5/d6, window, on the view in G)
; the menu for what is there
;--------------------------------------------------------------------
CtxOpen:
	movem.l	d2-d7/a2-a3,-(sp)
	bsr	CtxClose		; (one at a time)
	bsr.s	OnPage
	bne.s	.on
	clr.l	g_CtxTrap(a4)		; (not on the page: the menu bar's
	move.l	g_Window(a4),a0		;  next time)
	and.l	#~WFLG_RMBTRAP,wd_Flags(a0)
	bra	.x
.on:	jsr	DropHide
	lea	g_CtxAct(a4),a3		; a3 = the lines being made
	clr.b	g_CtxLink(a4)
	clr.b	g_CtxImg(a4)
	clr.b	g_CtxBg(a4)
	; a link (not a form's control)
	jsr	LinkAt
	tst.l	d0
	beq.s	.nolink
	move.l	d0,a2
	move.l	a2,a0
	jsr	FormIsControl
	tst.l	d0
	bne.s	.nolink
	move.l	a2,a0
	jsr	LinkTarget
	beq.s	.nolink
	lea	g_LinkUrl(a4),a0
	lea	JsScheme(pc),a1		; (javascript: does nothing here)
	jsr	StrIPrefix
	bne.s	.nolink
	lea	g_LinkUrl(a4),a0
	lea	g_CtxLink(a4),a1
	bsr	CopyU
	move.l	a2,a0
	bsr	LinkText
	move.b	#CX_LINKTAB,(a3)+
	move.b	#CX_LINKSAVE,(a3)+
	move.b	#CX_LINKCOPY,(a3)+
	move.b	#CX_LINKBM,(a3)+
	move.b	#CX_SEP,(a3)+
.nolink:
	; a picture
	moveq	#RT_IMAGE,d2
	bsr	RunAt
	beq.s	.noimg
	move.l	ru_Text(a0),a0		; its <img>
	jsr	ImgSrc
	beq.s	.noimg
	move.l	d0,a2
	tst.b	(a2)
	beq.s	.noimg
	move.l	a2,a0
	lea	DataScheme(pc),a1	; (data: URLs: in the page itself)
	jsr	StrIPrefix
	bne.s	.noimg
	move.l	a2,a1
	lea	g_CtxImg(a4),a2
	jsr	ResolveTo
	beq.s	.noimg
	move.b	#CX_IMGVIEW,(a3)+
	move.b	#CX_IMGTAB,(a3)+
	move.b	#CX_IMGSAVE,(a3)+
	move.b	#CX_IMGCOPY,(a3)+
	move.b	#CX_SEP,(a3)+
.noimg:	; a background picture: the box's there, else the page's
	moveq	#RT_RECT,d2
	bsr	RunAt
	beq.s	.pbg
	move.l	ru_Text(a0),d0
	bra.s	.bg
.pbg:	move.l	g_PageBgRec(a4),d0
.bg:	tst.l	d0
	beq.s	.nobg
	move.l	d0,a0
	lea	bg_Url(a0),a0
	tst.b	(a0)
	beq.s	.nobg
	lea	DataScheme(pc),a1
	jsr	StrIPrefix
	bne.s	.nobg
	lea	g_CtxBg(a4),a1
	bsr	CopyU
	move.b	#CX_BGTAB,(a3)+
	move.b	#CX_SEP,(a3)+
.nobg:	; the page
	lea	PageLines(pc),a0
	moveq	#PAGE_LINES-1,d0
.pl:	move.b	(a0)+,(a3)+
	dbf	d0,.pl
	lea	g_CtxAct(a4),a0
	sub.l	a0,a3
	move.l	a3,g_CtxN(a4)
	; the window: its size, at the pointer
	move.l	g_ScreenFont(a4),a0
	moveq	#0,d0
	move.w	tf_YSize(a0),d0
	addq.l	#4,d0
	move.l	d0,g_CtxLineH(a4)
	bsr	CtxSize			; d4 = width, d5 = height
	move.l	g_Screen(a4),a0		; d2/d3: at the pointer, on the screen
	move.w	sc_MouseX(a0),d2
	ext.l	d2
	move.w	sc_MouseY(a0),d3
	ext.l	d3
	move.l	d2,g_CtxX0(a4)
	move.l	d3,g_CtxY0(a4)
	move.l	g_Screen(a4),a1		; not fitting at the right or below:
	moveq	#0,d0			; left of the pointer, or above it
	move.w	sc_Width(a1),d0		; (never under it: a release where it
	sub.l	d4,d0			;  was pressed is no choice)
	cmp.l	d0,d2
	ble.s	.xw
	sub.l	d4,d2
.xw:	moveq	#0,d0
	move.w	sc_Height(a1),d0
	sub.l	d5,d0
	cmp.l	d0,d3
	ble.s	.yh
	sub.l	d5,d3
.yh:	tst.l	d2
	bpl.s	.x0
	moveq	#0,d2
.x0:	tst.l	d3
	bpl.s	.y0
	moveq	#0,d3
.y0:	lea	CtxTags,a1
	move.l	d2,4(a1)		; WA_Left
	move.l	d3,12(a1)		; WA_Top
	move.l	d4,20(a1)		; WA_Width
	move.l	d5,28(a1)		; WA_Height
	move.l	g_Screen(a4),36(a1)	; WA_CustomScreen
	suba.l	a0,a0
	INTUI	OpenWindowTagList
	move.l	d0,g_CtxWin(a4)
	beq.s	.x
	move.l	d0,a0			; its messages: to the main window's
	move.l	g_Window(a4),a1		; port
	move.l	wd_UserPort(a1),wd_UserPort(a0)
	move.l	#IDCMP_MOUSEBUTTONS|IDCMP_MOUSEMOVE|IDCMP_RAWKEY|IDCMP_INACTIVEWINDOW,d0
	INTUI	ModifyIDCMP
	moveq	#-1,d0
	move.l	d0,g_CtxSel(a4)
	clr.l	g_CtxMoved(a4)
	clr.l	g_CtxStay(a4)
	bsr	CtxDraw
	lea	LogCtx(pc),a0		; (for tests: "ctx" and its lines)
	lea	g_CtxAct(a4),a1
	move.l	g_CtxN(a4),d0
	bsr	LogLines
.x:	movem.l	(sp)+,d2-d7/a2-a3
	rts

; the page's lines (after what is under the pointer)
PageLines:	dc.b	CX_BACK,CX_FWD,CX_RELOAD,CX_SEP
		dc.b	CX_PAGESAVE,CX_PAGECOPY,CX_FIND,CX_SOURCE
PAGE_LINES	equ	*-PageLines
JsScheme:	dc.b	"javascript:",0
DataScheme:	dc.b	"data:",0
	even

; CopyU - URL a0 into a1 (URL_MAX)
CopyU:	move.l	#URL_MAX-1,d0
	jmp	StrCopyN

; LinkText - the text of the link a0 (its words, blanks between them
; made one space) into g_CtxTitle: its bookmark's title
LinkText:
	movem.l	d2/a2,-(sp)
	lea	g_CtxTitle(a4),a2
	move.l	#CTX_TITLE-1,d2		; (room)
	lea	.copy(pc),a1
	jsr	WalkText
	lea	g_CtxTitle(a4),a0	; (no blank at the end)
	cmp.l	a0,a2
	beq.s	.e
	cmp.b	#' ',-1(a2)
	bne.s	.e
	subq.l	#1,a2
.e:	clr.b	(a2)
	movem.l	(sp)+,d2/a2
	rts
.copy:	move.l	n_Data(a0),a1		; a text node a0: d2 bytes still fit
	move.l	n_Data2(a0),d0		; at a2
	bra.s	.ce
.cl:	move.b	(a1)+,d1
	cmp.b	#' ',d1
	bhi.s	.ch
	moveq	#' ',d1			; a blank: none at the start, none
	lea	g_CtxTitle(a4),a0	; after another
	cmp.l	a0,a2
	beq.s	.ce
	cmp.b	-1(a2),d1
	beq.s	.ce
.ch:	tst.l	d2
	beq.s	.cx
	subq.l	#1,d2
	move.b	d1,(a2)+
.ce:	subq.l	#1,d0
	bpl.s	.cl
.cx:	rts

; RunAt - the last run of type d2 under d5/d6 (window) on the view in
; G (RT_RECT: those with a background picture)
; Out: a0 = it, d0 = 1; or d0 = 0 (CCR set)
RunAt:
	movem.l	d2-d4/a2,-(sp)
	move.l	d5,d3
	sub.l	g_PageX(a4),d3		; d3/d4 = document x/y
	move.l	d6,d4
	sub.l	g_PageY(a4),d4
	add.l	g_ScrollY(a4),d4
	jsr	RunCount
	move.l	d0,d1
	move.l	g_Runs+buf_Data(a4),a2
	lsl.l	#5,d0			; (RUN_SIZEOF)
	add.l	d0,a2
.l:	lea	-RUN_SIZEOF(a2),a2
	subq.l	#1,d1
	bmi.s	.no
	cmp.b	ru_Type(a2),d2
	bne.s	.l
	cmp.b	#RT_RECT,d2
	bne.s	.in
	tst.l	ru_Text(a2)
	beq.s	.l
.in:	move.l	ru_Y(a2),d0
	cmp.l	d0,d4
	blt.s	.l
	move.w	ru_H(a2),a1		; (a1: the word as a long)
	add.l	a1,d0
	cmp.l	d0,d4
	bge.s	.l
	move.w	ru_X(a2),a1
	move.l	a1,d0
	cmp.l	d0,d3
	blt.s	.l
	move.w	ru_W(a2),a1
	add.l	a1,d0
	cmp.l	d0,d3
	bge.s	.l
	move.l	a2,a0
	moveq	#1,d0
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,d2-d4/a2
	rts

; CtxSize - Out: d4 = the menu's width, d5 = its height
CtxSize:
	movem.l	d2-d3/a2-a3,-(sp)
	lea	-rp_SIZEOF(sp),sp	; (a RastPort of its own: the screen's
	move.l	sp,a3			;  font)
	move.l	a3,a1
	GFX	InitRastPort
	move.l	a3,a1
	move.l	g_ScreenFont(a4),a0
	GFX	SetFont
	moveq	#0,d4
	moveq	#4,d5			; (2 above, 2 below)
	lea	g_CtxAct(a4),a2
	move.l	g_CtxN(a4),d2
	bra.s	.e
.l:	moveq	#0,d0
	move.b	(a2)+,d0
	bne.s	.it
	addq.l	#SEP_H,d5
	bra.s	.e
.it:	add.l	g_CtxLineH(a4),d5
	bsr	Label			; a0 = its text, d0 = length
	move.l	a3,a1
	GFX	TextLength
	ext.l	d0
	cmp.l	d0,d4
	bhs.s	.e
	move.l	d0,d4
.e:	dbf	d2,.l
	add.l	#20,d4			; (10 each side)
	lea	rp_SIZEOF(sp),sp
	movem.l	(sp)+,d2-d3/a2-a3
	rts

; Label - In: d0 = CX_xxx; Out: a0 = its text, d0 = its length
Label:	lea	Labels(pc),a0
	subq.l	#1,d0
	bra.s	.e
.l:	tst.b	(a0)+
	bne.s	.l
.e:	dbf	d0,.l
	move.l	a0,a1
.n:	tst.b	(a1)+
	bne.s	.n
	move.l	a1,d0
	sub.l	a0,d0
	subq.l	#1,d0
	rts
Labels:	dc.b	"Open link in new tab",0
	dc.b	"Save link as...",0
	dc.b	"Copy link address",0
	dc.b	"View picture",0
	dc.b	"Open picture in new tab",0
	dc.b	"Save picture as...",0
	dc.b	"Copy picture address",0
	dc.b	"Open background picture in new tab",0
	dc.b	"Back",0
	dc.b	"Forward",0
	dc.b	"Reload",0
	dc.b	"Save page as...",0
	dc.b	"Copy page address",0
	dc.b	"View source",0
	dc.b	"Add link to bookmarks",0
	dc.b	"Find in page",0
	even

;--------------------------------------------------------------------
; CtxDraw - the menu: its lines, the one under the pointer highlighted
;--------------------------------------------------------------------
CtxDraw:
	movem.l	d2-d7/a2-a3,-(sp)
	bsr	Prep
	beq	.x
	move.l	#$ffffff,d0		; white, a black edge
	bsr	Pen
	moveq	#0,d0
	moveq	#0,d1
	move.l	d6,d2
	subq.l	#1,d2
	move.l	d7,d3
	subq.l	#1,d3
	move.l	a3,a1
	GFX	RectFill
	moveq	#0,d0
	bsr	Pen
	move.l	a3,a1
	moveq	#0,d0
	moveq	#0,d1
	GFX	Move
	move.l	d6,d0
	subq.l	#1,d0
	moveq	#0,d1
	bsr	.dr
	move.l	d6,d0
	subq.l	#1,d0
	move.l	d7,d1
	subq.l	#1,d1
	bsr	.dr
	moveq	#0,d0
	move.l	d7,d1
	subq.l	#1,d1
	bsr	.dr
	moveq	#0,d0
	moveq	#0,d1
	bsr	.dr
	moveq	#0,d4			; d4 = the line
	moveq	#2,d5			; d5 = its y
	lea	g_CtxAct(a4),a2
.l:	cmp.l	g_CtxN(a4),d4
	bhs.s	.x
	tst.b	(a2,d4.l)
	bne.s	.it
	move.l	#$a0a0a0,d0		; between groups: a grey line
	bsr	Pen
	move.l	a3,a1
	moveq	#4,d0
	move.l	d5,d1
	addq.l	#SEP_H/2,d1
	GFX	Move
	move.l	d6,d0
	subq.l	#5,d0
	move.l	d5,d1
	addq.l	#SEP_H/2,d1
	bsr	.dr
	addq.l	#SEP_H,d5
	bra.s	.n
.it:	bsr	DrawLine
	add.l	g_CtxLineH(a4),d5
.n:	addq.l	#1,d4
	bra.s	.l
.x:	movem.l	(sp)+,d2-d7/a2-a3
	rts
.dr:	move.l	a3,a1
	GFX	Draw
	rts

; Prep - the menu's window to draw in
; Out: d0 = 0 if none (CCR set); else a3 = its RastPort (the screen's
; font, JAM1), d6 = width, d7 = height
Prep:	move.l	g_CtxWin(a4),d0
	beq.s	.x
	move.l	d0,a0
	move.l	wd_RPort(a0),a3
	moveq	#0,d6
	move.w	wd_Width(a0),d6
	moveq	#0,d7
	move.w	wd_Height(a0),d7
	move.l	a3,a1
	move.l	g_ScreenFont(a4),a0
	GFX	SetFont
	move.l	a3,a1
	moveq	#RP_JAM1,d0
	GFX	SetDrMd
	moveq	#1,d0
.x:	rts

; DrawLine - the item line d4 at y d5 (a3 = the RastPort, d6 = the
; width), white or (under the pointer) blue.  Each pixel is painted
; once, in its colour: the space around the text filled, the text
; drawn with its background (JAM2).  (Filled first and the text drawn
; on it, as the whole menu was, the lines flickered while the pointer
; moved over them.)
DrawLine:
	movem.l	d2-d7/a2,-(sp)
	lea	g_CtxAct(a4),a0
	moveq	#0,d0
	move.b	(a0,d4.l),d0
	bsr	Label
	move.l	a0,a2			; a2 = the text
	move.l	d0,d7			; d7 = its length
	bsr	.bg
	bsr	Pen
	move.l	a3,a1
	move.l	a2,a0
	move.l	d7,d0
	GFX	TextLength
	ext.l	d0			; right of the text
	add.l	#10,d0
	move.l	d5,d1
	addq.l	#2,d1
	move.l	d6,d2
	subq.l	#3,d2
	move.l	d5,d3
	add.l	g_CtxLineH(a4),d3
	subq.l	#3,d3
	bsr	.rf
	moveq	#2,d0			; left of it
	move.l	d5,d1
	addq.l	#2,d1
	moveq	#9,d2
	bsr	.rf
	moveq	#2,d0			; above
	move.l	d5,d1
	move.l	d6,d2
	subq.l	#3,d2
	move.l	d5,d3
	addq.l	#1,d3
	bsr	.rf
	moveq	#2,d0			; below
	move.l	d5,d1
	add.l	g_CtxLineH(a4),d1
	subq.l	#2,d1
	move.l	d1,d3
	addq.l	#1,d3
	bsr	.rf
	bsr	.bg			; the text, on its background
	jsr	GetPen
	move.l	a3,a1
	GFX	SetBPen
	moveq	#0,d0
	cmp.l	g_CtxSel(a4),d4
	bne.s	.fg
	move.l	#$ffffff,d0
.fg:	bsr	Pen
	move.l	a3,a1
	moveq	#RP_JAM2,d0
	GFX	SetDrMd
	move.l	a3,a1
	moveq	#10,d0
	move.l	d5,d1
	addq.l	#2,d1
	add.w	rp_TxBaseline(a3),d1
	GFX	Move
	move.l	a3,a1
	move.l	a2,a0
	move.l	d7,d0
	GFX	Text
	move.l	a3,a1
	moveq	#RP_JAM1,d0
	GFX	SetDrMd
	movem.l	(sp)+,d2-d7/a2
	rts
.rf:	move.l	a3,a1
	GFX	RectFill
	rts
.bg:	move.l	#$ffffff,d0		; d0 = the background
	cmp.l	g_CtxSel(a4),d4
	bne.s	.b
	move.l	#$3b67a2,d0
.b:	rts

; LineY - Out: d5 = the y of line d4
LineY:	moveq	#2,d5
	moveq	#0,d0
	lea	g_CtxAct(a4),a0
.l:	cmp.l	d4,d0
	beq.s	.x
	tst.b	(a0,d0.l)
	bne.s	.it
	addq.l	#SEP_H,d5
	bra.s	.n
.it:	add.l	g_CtxLineH(a4),d5
.n:	addq.l	#1,d0
	bra.s	.l
.x:	rts

; Pen - d0 = $RRGGBB as the RastPort a3's pen
Pen:	jsr	GetPen
	move.l	a3,a1
	GFX	SetAPen
	rts

; LineAt - the line at y d1 (the menu's window)
; Out: d0 = it, -1 if none or a line between groups (CCR set)
LineAt:
	movem.l	d2-d3/a2,-(sp)
	moveq	#0,d2			; the line
	moveq	#2,d3			; its y
	lea	g_CtxAct(a4),a2
.l:	cmp.l	g_CtxN(a4),d2
	bhs.s	.no
	cmp.l	d3,d1
	blt.s	.no
	tst.b	(a2,d2.l)
	bne.s	.it
	addq.l	#SEP_H,d3
	cmp.l	d3,d1
	blt.s	.no
	bra.s	.n
.it:	add.l	g_CtxLineH(a4),d3
	cmp.l	d3,d1
	blt.s	.yes
.n:	addq.l	#1,d2
	bra.s	.l
.yes:	move.l	d2,d0
	bra.s	.x
.no:	moveq	#-1,d0
.x:	movem.l	(sp)+,d2-d3/a2
	tst.l	d0
	rts

;--------------------------------------------------------------------
; CtxEvent - a message for the menu (d2 = class, d3 = code; the main
; window's right button release too, if it came before the menu's
; window was active)
;--------------------------------------------------------------------
CtxEvent:
	movem.l	d2-d3,-(sp)
	move.l	g_CtxWin(a4),d0
	beq	.x
	move.l	d0,a0
	cmp.l	#IDCMP_INACTIVEWINDOW,d2	; (another window clicked: that
	beq	.gone				;  one stays active)
	cmp.l	#IDCMP_RAWKEY,d2
	beq	.key
	; where the pointer is (the screen's: the window's may not be
	; up to date before it is active): the line under it, moved since?
	move.l	g_Screen(a4),a1
	move.w	sc_MouseX(a1),d0
	ext.l	d0
	sub.w	wd_LeftEdge(a0),d0
	moveq	#-1,d1			; (outside: none)
	tst.w	d0
	bmi.s	.sel
	cmp.w	wd_Width(a0),d0
	bge.s	.sel
	move.w	sc_MouseY(a1),d1
	sub.w	wd_TopEdge(a0),d1
	ext.l	d1
	bsr	LineAt
	move.l	d0,d1
.sel:	bsr	Select
	move.l	g_Screen(a4),a1		; moved more than a little?
	move.w	sc_MouseX(a1),d0
	ext.l	d0
	sub.l	g_CtxX0(a4),d0
	bpl.s	.ax
	neg.l	d0
.ax:	cmp.l	#CTX_SLACK,d0
	bhi.s	.mv
	move.w	sc_MouseY(a1),d0
	ext.l	d0
	sub.l	g_CtxY0(a4),d0
	bpl.s	.ay
	neg.l	d0
.ay:	cmp.l	#CTX_SLACK,d0
	bls.s	.nm
.mv:	moveq	#1,d0
	move.l	d0,g_CtxMoved(a4)
.nm:	cmp.l	#IDCMP_MOUSEBUTTONS,d2
	bne	.x
	cmp.w	#IECODE_LBUTTON|IECODE_UP_PREFIX,d3
	beq.s	.click
	cmp.w	#IECODE_RBUTTON|IECODE_UP_PREFIX,d3
	bne	.x
	tst.l	g_CtxStay(a4)		; the right button released: a click
	bne.s	.click			; on the menu kept open; the pointer
	tst.l	g_CtxMoved(a4)		; moved: where it is now
	bne.s	.click
	moveq	#1,d0			; not moved: it stays open, for a click
	move.l	d0,g_CtxStay(a4)
	bra.s	.x
.click:	move.l	g_CtxSel(a4),d0		; on a line: that; elsewhere: closed
	bmi.s	.close
	bra.s	.do
.key:	cmp.w	#RAW_ESC,d3
	beq.s	.close
	cmp.w	#RAW_RETURN,d3
	beq.s	.ret
	cmp.w	#RAW_ENTER,d3
	beq.s	.ret
	moveq	#1,d1
	cmp.w	#RAW_DOWN,d3
	beq.s	.mvk
	moveq	#-1,d1
	cmp.w	#RAW_UP,d3
	bne.s	.x
.mvk:	move.l	g_CtxSel(a4),d0		; the next line (not between
.nk:	add.l	d1,d0			;  groups), round
	bpl.s	.k1
	move.l	g_CtxN(a4),d0
	subq.l	#1,d0
.k1:	cmp.l	g_CtxN(a4),d0
	blo.s	.k2
	moveq	#0,d0
.k2:	lea	g_CtxAct(a4),a1
	tst.b	(a1,d0.l)
	beq.s	.nk
	move.l	d0,d1
	bsr.s	Select
	moveq	#1,d0			; (keys: the menu stays for them)
	move.l	d0,g_CtxStay(a4)
	bra.s	.x
.ret:	move.l	g_CtxSel(a4),d0
	bmi.s	.x
.do:	lea	g_CtxAct(a4),a1		; closed, then done
	moveq	#0,d2
	move.b	(a1,d0.l),d2
	bsr	CtxEnd
	move.l	d2,d0
	bsr	Do
	bra.s	.x
.close:	bsr	CtxEnd
	bra.s	.x
.gone:	bsr	CtxClose
.x:	movem.l	(sp)+,d2-d3
	rts

;--------------------------------------------------------------------
; CtxMain - (the menu open) a message of the main window (d2 = class,
; d3 = code): the menu's, if it is for it
; Out: d0 = 1 if it was (then nothing else is done with it) (CCR set)
;--------------------------------------------------------------------
CtxMain:
	cmp.l	#IDCMP_MOUSEMOVE,d2
	beq.s	.ctx
	cmp.l	#IDCMP_RAWKEY,d2
	beq.s	.ctx
	cmp.l	#IDCMP_MOUSEBUTTONS,d2
	bne.s	.ni
	cmp.w	#IECODE_RBUTTON|IECODE_UP_PREFIX,d3
	beq.s	.ctx
	cmp.w	#IECODE_LBUTTON,d3	; the left button elsewhere: closed,
	bne.s	.yes			; the click taken (others: nothing)
	bsr	CtxClose
	bra.s	.yes
.ni:	cmp.l	#IDCMP_INTUITICKS,d2
	beq.s	.no
	cmp.l	#IDCMP_REFRESHWINDOW,d2
	beq.s	.no
	cmp.l	#IDCMP_INACTIVEWINDOW,d2	; another window active: closed,
	bne.s	.cl				; unless it is the menu's (clicked)
	move.l	g_IntuitionBase(a4),a0
	move.l	ib_ActiveWindow(a0),d0
	cmp.l	g_CtxWin(a4),d0
	beq.s	.yes
	bra.s	.cl
.no:	moveq	#0,d0			; (ticks, refreshes: as ever)
	rts
.cl:	bsr	CtxClose		; (gadgets, the menu bar, the window
	moveq	#0,d0			;  closed or sized: closed, then done
	rts				;  as ever)
.ctx:	bsr	CtxEvent
.yes:	moveq	#1,d0
	rts

; Select - the line under the pointer is d1 (-1: none): that one and
; the one before drawn again (only they)
; (a0 kept)
Select:	cmp.l	g_CtxSel(a4),d1
	beq.s	.x
	movem.l	d2-d7/a0/a3,-(sp)
	move.l	g_CtxSel(a4),d2
	move.l	d1,g_CtxSel(a4)
	bsr	Prep
	beq.s	.d
	move.l	d2,d4
	bsr.s	.one
	move.l	g_CtxSel(a4),d4
	bsr.s	.one
.d:	movem.l	(sp)+,d2-d7/a0/a3
.x:	rts
.one:	tst.l	d4
	bmi.s	.r
	bsr	LineY
	bra	DrawLine
.r:	rts

; Do - what line d0 (CX_xxx) says
Do:	movem.l	d2,-(sp)
	move.l	d0,d2
	lea	LogCtxDo(pc),a0		; (for tests: "ctxdo N")
	suba.l	a1,a1
	jsr	LogEvent
	lea	Does(pc),a0
	add.w	d2,d2
	add.w	-2(a0,d2.w),a0
	jsr	(a0)
	movem.l	(sp)+,d2
	rts
Does:	dc.w	LinkTab-Does,LinkSave-Does,LinkCopy-Does
	dc.w	ImgView-Does,ImgTab-Does,ImgSave-Does,ImgCopy-Does
	dc.w	BgTab-Does
	dc.w	Back-Does,Fwd-Does,Reload-Does
	dc.w	PageSave-Does,PageCopy-Does,Source-Does
	dc.w	LinkBm-Does,Find-Does

LinkTab:	lea	g_CtxLink(a4),a0
NewTab:		suba.l	a1,a1		; a tab of its own, behind (as the
		moveq	#0,d0		; middle button does)
		jmp	TabNew
LinkSave:	lea	g_CtxLink(a4),a0
		jmp	SaveUrl
LinkCopy:	lea	g_CtxLink(a4),a0
		jmp	ClipUrl
ImgView:	lea	g_CtxImg(a4),a0
		moveq	#NAV_HISTORY,d0
		jmp	NavGo
ImgTab:		lea	g_CtxImg(a4),a0
		bra.s	NewTab
ImgSave:	lea	g_CtxImg(a4),a0
		jmp	SaveUrl
ImgCopy:	lea	g_CtxImg(a4),a0
		jmp	ClipUrl
BgTab:		lea	g_CtxBg(a4),a0
		bra.s	NewTab
Back:		jmp	NavBack
Fwd:		jmp	NavForward
Reload:		jmp	NavReload
PageSave:	jmp	SavePage
PageCopy:	jmp	CopyPageAddr
Source:		jmp	ViewSource
LinkBm:		lea	g_CtxLink(a4),a0	; (no text: the URL its title)
		lea	g_CtxTitle(a4),a1
		tst.b	(a1)
		bne.s	.t
		move.l	a0,a1
.t:		jmp	BookmarkTo
Find:		jmp	FindStart

;--------------------------------------------------------------------
; CtxClose - the menu's window closed (its messages taken back from
; the shared port first), the main window active again
;--------------------------------------------------------------------
CtxClose:
	move.l	g_CtxWin(a4),d0
	beq.s	.x
	movem.l	a2-a3,-(sp)
	move.l	d0,a3
	clr.l	g_CtxWin(a4)
	EXEC	Forbid
	move.l	wd_UserPort(a3),a0	; those still waiting
	move.l	MP_MSGLIST+LH_HEAD(a0),a2
.m:	move.l	LN_SUCC(a2),-(sp)
	beq.s	.md
	cmp.l	im_IDCMPWindow(a2),a3
	bne.s	.mn
	move.l	a2,a1
	EXEC	Remove
	move.l	a2,a1
	EXEC	ReplyMsg
.mn:	move.l	(sp)+,a2
	bra.s	.m
.md:	addq.l	#4,sp
	clr.l	wd_UserPort(a3)
	move.l	a3,a0
	moveq	#0,d0
	INTUI	ModifyIDCMP
	EXEC	Permit
	move.l	a3,a0
	INTUI	CloseWindow
	lea	LogCtx(pc),a0		; ("ctx 0")
	moveq	#0,d0
	suba.l	a1,a1
	jsr	LogEvent
	movem.l	(sp)+,a2-a3
.x:	rts

; CtxEnd - the menu closed, the main window active again
CtxEnd:	bsr	CtxClose
	move.l	g_Window(a4),d0
	beq.s	.x
	move.l	d0,a0
	INTUI	ActivateWindow
.x:	rts

; LogLines - (for tests) "ctx N" and the lines' actions: a0, d0 lines
; at a1
LogLines:
	movem.l	d2/a2,-(sp)
	move.l	d0,d2
	move.l	a1,a2
	suba.l	a1,a1
	jsr	LogEvent
	bra.s	.e
.l:	moveq	#0,d0
	move.b	(a2)+,d0
	beq.s	.e
	lea	LogCtxLine(pc),a0
	suba.l	a1,a1
	jsr	LogEvent
.e:	dbf	d2,.l
	movem.l	(sp)+,d2/a2
	rts

LogCtx:		dc.b	"ctx",0
LogCtxLine:	dc.b	"ctxline",0
LogCtxDo:	dc.b	"ctxdo",0
	even

	section	data,data
CtxTags:
	dc.l	WA_Left,0,WA_Top,0,WA_Width,0,WA_Height,0
	dc.l	WA_CustomScreen,0
	dc.l	WA_Borderless,1,WA_Activate,0,WA_RMBTrap,1
	dc.l	WA_ReportMouse,1
	dc.l	WA_SmartRefresh,1,WA_NoCareRefresh,1,WA_IDCMP,0
	dc.l	TAG_DONE
