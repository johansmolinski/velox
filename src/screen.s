;
; screen.s - Velox's own screen
;
; Velox opens on Workbench (or the public screen of PUBSCREEN=), or on
; a screen of its own when Velox/ScreenMode names a mode: the menu item
; Screen mode... (the ASL screen mode requester) writes it, "ID W H D
; OSCAN AUTOSCROLL" with the ID in hex (main.s SetScreenMode reads
; it).  The screen is public as "Velox" (so other programs' windows
; can open on it), shares its pens (PalInit gets them all for its
; colour cube), and the window is a backdrop on all of it below the
; screen's bar; the status line is the screen's title then.
;
; A new mode applies when Velox starts again: it restarts in place
; (main.s Renew), with its tabs (tabs.s RestartNote, RestartTabs).
;

	include	"velox.i"
	include	"lvo/asl_lib.i"
	include	"graphics/gfx.i"
	include	"dos/var.i"

	xdef	ScreenOpen,ScreenClose,ScreenQuitOk,ScreenFailed
	xdef	ScreenMenu,ScreenWbMenu,ScreenRestart
	xref	LogEvent,FmtDec,Hex8,GuiStatus

	section	code,code

;--------------------------------------------------------------------
; ScreenOpen - open Velox's own screen (g_ScrMode, g_ScrW...): public
; as "Velox" (if no other Velox has that name), made public
; Out: d0 = the screen (g_Screen, g_ScrOwn 1) or 0 (g_ScrErr) (CCR set)
;--------------------------------------------------------------------
ScreenOpen:
	move.l	g_ScrMode(a4),ScrTagId+4
	move.l	g_ScrW(a4),ScrTagW+4
	move.l	g_ScrH(a4),ScrTagH+4
	move.l	g_ScrD(a4),ScrTagD+4
	move.l	g_ScrOscan(a4),d0
	bne.s	.o
	moveq	#OSCAN_TEXT,d0
.o:	move.l	d0,ScrTagO+4
	move.l	g_ScrAuto(a4),ScrTagA+4
	lea	g_ScrErr(a4),a0
	move.l	a0,ScrTagErr+4
	move.l	#SA_PubName,ScrTagPub
	suba.l	a0,a0
	lea	ScrTags,a1
	INTUI	OpenScreenTagList
	tst.l	d0
	bne.s	.ok
	cmp.l	#OSERR_PUBNOTUNIQUE,g_ScrErr(a4)	; another Velox has the
	bne.s	.no					; name: one without
	move.l	#TAG_IGNORE,ScrTagPub
	suba.l	a0,a0
	lea	ScrTags,a1
	INTUI	OpenScreenTagList
	tst.l	d0
	beq.s	.no
.ok:	move.l	d0,g_Screen(a4)
	moveq	#1,d1
	move.l	d1,g_ScrOwn(a4)
	move.l	d0,a0			; public now (without a name: nothing
	moveq	#0,d0			;  happens)
	INTUI	PubScreenStatus
	move.l	g_Screen(a4),d0
	rts
.no:	moveq	#0,d0
	rts

;--------------------------------------------------------------------
; ScreenClose - (GuiClose: the window closed) close Velox's own screen:
; made private first; if another program's window is still on it
; (ScreenQuitOk asked for them to go), tried again for 5 s, then left
; open (it cannot be closed under a window)
;--------------------------------------------------------------------
ScreenClose:
	move.l	d2,-(sp)
	move.l	g_Screen(a4),d0
	beq.s	.x
	move.l	d0,a0
	moveq	#PSNF_PRIVATE,d0
	INTUI	PubScreenStatus
	moveq	#50-1,d2
.c:	move.l	g_Screen(a4),a0
	INTUI	CloseScreen
	tst.l	d0
	bne.s	.gone
	moveq	#5,d1
	DOS	Delay
	dbf	d2,.c
.gone:	clr.l	g_Screen(a4)
	clr.l	g_ScrOwn(a4)
.x:	move.l	(sp)+,d2
	rts

;--------------------------------------------------------------------
; ScreenQuitOk - (quitting) are other programs' windows on Velox's own
; screen?  Then the user is asked to close them first.
; Out: d0 = 1 if Velox may end (CCR set)
;--------------------------------------------------------------------
ScreenQuitOk:
	tst.l	g_ScrOwn(a4)
	beq.s	.yes
	bsr.s	Visitors
	beq.s	.yes
	movem.l	a2-a3,-(sp)
	lea	LogVisitors(pc),a0	; (for tests)
	suba.l	a1,a1
	jsr	LogEvent
	move.l	g_Window(a4),a0
	lea	VisitEasy(pc),a1
	suba.l	a2,a2
	suba.l	a3,a3
	INTUI	EasyRequestArgs
	movem.l	(sp)+,a2-a3
	moveq	#0,d0
	rts
.yes:	moveq	#1,d0
	rts

; Visitors - Out: d0 = the windows of other programs on Velox's screen
; (CCR set)
Visitors:
	move.l	d2,-(sp)
	moveq	#0,d2
	INTUI	LockPubScreenList
	move.l	d0,a0
	move.l	LH_HEAD(a0),a0
.l:	tst.l	LN_SUCC(a0)
	beq.s	.u
	move.l	psn_Screen(a0),d0
	cmp.l	g_Screen(a4),d0
	bne.s	.n
	move.w	psn_VisitorCount(a0),d2
	ext.l	d2
	bra.s	.u
.n:	move.l	LN_SUCC(a0),a0
	bra.s	.l
.u:	INTUI	UnlockPubScreenList
	move.l	d2,d0
	movem.l	(sp)+,d2
	rts

;--------------------------------------------------------------------
; ScreenFailed - (GuiOpen, on Workbench: the window is open) if Velox's
; own screen was wanted but did not open, say so (the mode, the error)
;--------------------------------------------------------------------
ScreenFailed:
	tst.l	g_ScrWant(a4)
	beq.s	.x
	tst.l	g_ScrOwn(a4)
	bne.s	.x
	movem.l	a2-a3,-(sp)
	lea	LogScrFail(pc),a0	; (for tests)
	suba.l	a1,a1
	move.l	g_ScrErr(a4),d0
	jsr	LogEvent
	lea	g_ScrErr(a4),a0		; the arguments: ID, error
	move.l	(a0),-(sp)
	move.l	g_ScrMode(a4),-(sp)
	move.l	g_Window(a4),a0
	lea	FailEasy(pc),a1
	suba.l	a2,a2
	move.l	sp,a3
	INTUI	EasyRequestArgs
	addq.l	#8,sp
	movem.l	(sp)+,a2-a3
.x:	rts

;--------------------------------------------------------------------
; ScreenMenu - Screen mode...: the ASL screen mode requester (the
; screen shown first); the mode chosen goes to Velox/ScreenMode (ENVARC
; too), and Velox restarts on it if the user wants
;--------------------------------------------------------------------
ScreenMenu:
	movem.l	d2-d4/a2-a3,-(sp)
	moveq	#0,d4			; d4 = 1: chosen
	lea	AslName(pc),a1
	moveq	#38,d0
	EXEC	OpenLibrary
	move.l	d0,a3			; a3 = asl.library
	tst.l	d0
	bne.s	.lib
	lea	MsgNoAsl(pc),a0
	jsr	GuiStatus
	bra	.x
.lib:	move.l	g_Screen(a4),a2		; what it begins with: the screen
	lea	sc_ViewPort(a2),a0	; shown
	GFX	GetVPModeID
	move.l	d0,SmTagId+4
	moveq	#0,d0
	move.w	sc_Width(a2),d0
	move.l	d0,SmTagW+4
	move.w	sc_Height(a2),d0
	move.l	d0,SmTagH+4
	move.l	sc_RastPort+rp_BitMap(a2),a0
	move.l	#BMA_DEPTH,d1
	GFX	GetBitMapAttr
	move.l	d0,SmTagD+4
	move.l	g_Window(a4),SmTagWin+4
	moveq	#ASL_ScreenModeRequest,d0
	lea	SmTags,a0
	move.l	a3,a6
	jsr	_LVOAllocAslRequest(a6)
	move.l	d0,a2			; a2 = the requester
	tst.l	d0
	beq.s	.close
	move.l	a2,a0
	suba.l	a1,a1
	move.l	a3,a6
	jsr	_LVOAslRequest(a6)
	tst.l	d0
	beq.s	.free			; (cancelled)
	lea	g_VarBuf(a4),a0		; "ID W H D OSCAN AUTOSCROLL"
	move.l	sm_DisplayID(a2),d0
	jsr	Hex8
	move.l	sm_DisplayWidth(a2),d0
	bsr.s	.num
	move.l	sm_DisplayHeight(a2),d0
	bsr.s	.num
	moveq	#0,d0
	move.w	sm_DisplayDepth(a2),d0
	bsr.s	.num
	moveq	#0,d0
	move.w	sm_OverscanType(a2),d0
	bsr.s	.num
	moveq	#0,d0
	move.w	sm_AutoScroll(a2),d0
	bsr.s	.num
	lea	VarScrMode(pc),a0
	move.l	a0,d1
	lea	g_VarBuf(a4),a0
	move.l	a0,d2
	moveq	#-1,d3			; (NUL terminated)
	move.l	#GVF_GLOBAL_ONLY|GVF_SAVE_VAR,d4
	DOS	SetVar
	moveq	#1,d4
.free:	move.l	a2,a0
	move.l	a3,a6
	jsr	_LVOFreeAslRequest(a6)
.close:	move.l	a3,a1
	EXEC	CloseLibrary
	tst.l	d4
	beq.s	.x
	bsr.s	ScreenRestart
.x:	movem.l	(sp)+,d2-d4/a2-a3
	rts
; .num - a blank and d0 in decimal at a0 (advanced)
.num:	move.b	#' ',(a0)+
	jmp	FmtDec

;--------------------------------------------------------------------
; ScreenWbMenu - Workbench screen: Velox/ScreenMode deleted (ENVARC
; too); on its own screen now, Velox restarts on Workbench if the user
; wants
;--------------------------------------------------------------------
ScreenWbMenu:
	movem.l	d2,-(sp)
	lea	VarScrMode(pc),a0
	move.l	a0,d1
	move.l	#GVF_GLOBAL_ONLY|GVF_SAVE_VAR,d2
	DOS	DeleteVar
	movem.l	(sp)+,d2
	tst.l	g_ScrOwn(a4)
	beq.s	.x
	bra.s	ScreenRestart
.x:	rts

;--------------------------------------------------------------------
; ScreenRestart - the screen chosen comes when Velox starts again: now
; (the user is asked)?  Then Velox ends and starts again (GuiEventLoop,
; main.s), its tabs opened again.
;--------------------------------------------------------------------
ScreenRestart:
	movem.l	a2-a3,-(sp)
	move.l	g_Window(a4),a0
	lea	RestartEasy(pc),a1
	suba.l	a2,a2
	suba.l	a3,a3
	INTUI	EasyRequestArgs
	movem.l	(sp)+,a2-a3
	tst.l	d0			; 1: Restart now, 0: Later
	beq.s	.x
	moveq	#1,d0
	move.l	d0,g_RestartReq(a4)
	move.l	d0,g_Quit(a4)
.x:	rts

;====================================================================
	section	data,data
;====================================================================
ScrTags:
ScrTagId:	dc.l	SA_DisplayID,0
ScrTagW:	dc.l	SA_Width,640
ScrTagH:	dc.l	SA_Height,480
ScrTagD:	dc.l	SA_Depth,8
ScrTagO:	dc.l	SA_Overscan,OSCAN_TEXT
ScrTagA:	dc.l	SA_AutoScroll,1
ScrTagErr:	dc.l	SA_ErrorCode,0
ScrTagPub:	dc.l	SA_PubName,ScrPubName
	dc.l	SA_Title,ScrTitle
	dc.l	SA_Pens,ScrPens
	dc.l	SA_SharePens,1
	dc.l	SA_SysFont,1
	dc.l	SA_FullPalette,1
	dc.l	TAG_DONE

SmTags:
SmTagWin:	dc.l	ASLSM_Window,0
	dc.l	ASLSM_SleepWindow,1
	dc.l	ASLSM_TitleText,SmTitle
SmTagId:	dc.l	ASLSM_InitialDisplayID,0
SmTagW:		dc.l	ASLSM_InitialDisplayWidth,640
SmTagH:		dc.l	ASLSM_InitialDisplayHeight,480
SmTagD:		dc.l	ASLSM_InitialDisplayDepth,8
	dc.l	ASLSM_DoWidth,1
	dc.l	ASLSM_DoHeight,1
	dc.l	ASLSM_DoDepth,1
	dc.l	ASLSM_DoOverscanType,1
	dc.l	ASLSM_DoAutoScroll,1
	dc.l	ASLSM_MinWidth,640
	dc.l	ASLSM_MinHeight,200
	dc.l	ASLSM_PropertyMask,DIPF_IS_HAM|DIPF_IS_DUALPF|DIPF_IS_EXTRAHALFBRITE
	dc.l	ASLSM_PropertyFlags,0	; (none of those)
	dc.l	TAG_DONE
ScrPens:	dc.w	-1		; (the 3D look)

;====================================================================
	section	code,code
;====================================================================
VisitEasy:
	dc.l	EasyStruct_SIZEOF,0,EasyTitle,VisitText,EasyOk
FailEasy:
	dc.l	EasyStruct_SIZEOF,0,EasyTitle,FailText,EasyOk
RestartEasy:
	dc.l	EasyStruct_SIZEOF,0,EasyTitle,RestartText,RestartGads

ScrPubName:	dc.b	"Velox",0
ScrTitle:	dc.b	"Velox "
	VERSION_STR
	dc.b	0
SmTitle:	dc.b	"Velox's screen",0
EasyTitle:	dc.b	"Velox",0
EasyOk:		dc.b	"OK",0
VisitText:	dc.b	"Other programs have windows on Velox's",10
		dc.b	"screen: close them first.",0
FailText:	dc.b	"Velox's screen (mode %08lx) could not be",10
		dc.b	"opened (error %ld): Velox is on Workbench.",10
		dc.b	"Screen mode... chooses another.",0
RestartText:	dc.b	"Velox uses the new screen when it starts",10
		dc.b	"again (with these tabs).",0
RestartGads:	dc.b	"Restart now|Later",0
VarScrMode:	dc.b	"Velox/ScreenMode",0
AslName:	dc.b	"asl.library",0
MsgNoAsl:	dc.b	"asl.library is missing",0
LogVisitors:	dc.b	"visitors",0
LogScrFail:	dc.b	"screenfail",0
	even
