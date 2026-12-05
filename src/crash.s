;
; crash.s - a crash report.  Velox's processes (the main one, the image
; decoder's, the TLS one) take their CPU exceptions (a bad pointer
; called, an address error, an illegal instruction ...) in CrashTrap:
; it keeps the registers and the exception frame and goes on in the
; process itself, on a stack of its own, in CrashReport.  That appends
; a report to Velox.crash in Velox's drawer: the error, the PC as an
; offset into Velox's code (as `vlink -M` maps it), the registers, the
; values on the stack that point into the code (the calls it was in),
; and the page.  Then it shows the usual Suspend/Reboot requester, with
; where the report went.  A crash while reporting one goes to what the
; process had (DOS's requester).
;

	include	"velox.i"
	include	"exec/execbase.i"
	include	"buildid.i"
	include	"dos/datetime.i"
	include	"exec/tasks.i"

	xdef	CrashInit,CrashExit,CrashHere,CrashBye
	xref	G

CRASH_SLOTS	equ	4		; processes: main, decoder, TLS, spare
CRASH_STACK	equ	4096
CRASH_TEXT	equ	3072
CRASH_SCAN	equ	256		; stack longs looked through for calls

	section	code,code

;--------------------------------------------------------------------
; CrashInit - (Main, the libraries open) where reports go (Velox's
; drawer, else RAM:), Velox's code (a0 = its start), and this process
; reporting
;--------------------------------------------------------------------
CrashInit:
	movem.l	d2-d3/a2,-(sp)
	move.l	a0,CrashCode
	move.l	-8(a0),d0		; (the segment's length, its 8 bytes in)
	subq.l	#8,d0
	cmp.l	#4<<20,d0		; (not a segment: no offsets)
	bls.s	.cs
	moveq	#0,d0
.cs:	move.l	d0,CrashSize
	DOS	GetProgramDir
	move.l	d0,d1
	beq.s	.ram
	move.l	#CrashPath,d2
	move.l	#200,d3
	DOS	NameFromLock
	tst.l	d0
	beq.s	.ram
	move.l	#CrashPath,d1
	move.l	#CrashName,d2
	move.l	#256,d3
	DOS	AddPart
	tst.l	d0
	bne.s	.in
.ram:	lea	CrashRam(pc),a0
	lea	CrashPath,a1
.rc:	move.b	(a0)+,(a1)+
	bne.s	.rc
.in:	bsr.s	CrashHere
	movem.l	(sp)+,d2-d3/a2
	rts

;--------------------------------------------------------------------
; CrashHere - this process's CPU exceptions to CrashTrap (its own
; handler kept for after)
;--------------------------------------------------------------------
CrashHere:
	move.l	a2,-(sp)
	EXEC	Forbid
	suba.l	a1,a1
	jsr	_LVOFindTask(a6)
	move.l	d0,a0
	lea	CrashSlots,a2
	moveq	#CRASH_SLOTS-1,d1
.l:	tst.l	(a2)
	beq.s	.free
	addq.l	#8,a2
	dbf	d1,.l
	bra.s	.x			; (no room: as it was)
.free:	move.l	a0,(a2)
	move.l	TC_TRAPCODE(a0),4(a2)
	move.l	#CrashTrap,TC_TRAPCODE(a0)
.x:	jsr	_LVOPermit(a6)
	move.l	(sp)+,a2
	rts

;--------------------------------------------------------------------
; CrashBye, CrashExit - (a process ending; Main at the end) its own
; handler back
;--------------------------------------------------------------------
CrashExit:
CrashBye:
	EXEC	Forbid
	suba.l	a1,a1
	jsr	_LVOFindTask(a6)
	lea	CrashSlots,a0
	moveq	#CRASH_SLOTS-1,d1
.l:	cmp.l	(a0),d0
	beq.s	.me
	addq.l	#8,a0
	dbf	d1,.l
	bra.s	.x
.me:	move.l	d0,a1
	move.l	4(a0),TC_TRAPCODE(a1)
	clr.l	(a0)
.x:	jmp	_LVOPermit(a6)

;--------------------------------------------------------------------
; CrashTrap - (supervisor mode, from Exec: the trap number on the
; stack, then the exception frame) the registers, PC, SR and the fault
; address kept; the frame replaced by one that goes on in CrashReport
; in user mode
;--------------------------------------------------------------------
CrashTrap:
	tst.b	CrashBusy
	bne.s	.chain
	st	CrashBusy
	movem.l	d0-d7/a0-a6,CrashRegs
	move.l	usp,a0
	move.l	a0,CrashRegs+15*4
	move.l	(sp)+,CrashTrapNo
	move.w	(sp),CrashSR
	move.l	2(sp),CrashPC
	moveq	#0,d0
	move.w	6(sp),d0
	move.w	d0,CrashFmt
	lsr.w	#8,d0			; the frame's format
	lsr.w	#4,d0
	clr.l	CrashFault
	move.b	FaultAt(pc,d0.w),d1	; the fault address, if it has one
	beq.s	.nf
	ext.w	d1
	move.l	(sp,d1.w),CrashFault
.nf:	moveq	#0,d1
	move.b	FrameSize(pc,d0.w),d1
	add.l	d1,sp			; the frame gone
	clr.w	-(sp)			; format 0: to CrashReport, user mode
	pea	CrashReport(pc)
	clr.w	-(sp)
	rte
.chain:	subq.l	#4,sp			; (a crash while reporting one: the
	movem.l	d0-d1/a0,-(sp)		;  process's own handler, as Exec
	move.l	4.w,a0			;  calls it)
	move.l	ThisTask(a0),d0
	lea	CrashSlots,a0
	moveq	#CRASH_SLOTS-1,d1
.cl:	cmp.l	(a0),d0
	beq.s	.cf
	addq.l	#8,a0
	dbf	d1,.cl
	lea	CrashSlots,a0		; (not found: the first one's)
.cf:	move.l	4(a0),12(sp)
	movem.l	(sp)+,d0-d1/a0
	rts
; by the frame's format (0-15): its bytes, and where the fault address
; is in it (0: none): 68020/030 bus faults ($A, $B), 68040 access
; errors (7), 68060 access faults (4), trap frames (2)
FrameSize:	dc.b	8,8,12,12,16,8,8,60,58,20,32,92,24,8,8,8
FaultAt:	dc.b	0,0,8,0,8,0,0,20,0,0,16,16,0,0,0,0

;--------------------------------------------------------------------
; CrashReport - (user mode, in the process that crashed, on its own
; stack) the report into Velox.crash, then the requester: Suspend
; waits for ever, Reboot reboots
;--------------------------------------------------------------------
CrashReport:
	lea	CrashStack+CRASH_STACK,sp
	lea	G,a4
	move.l	4.w,a6
	suba.l	a1,a1
	jsr	_LVOFindTask(a6)
	move.l	d0,a2			; a2 = the task
	move.l	TC_SPUPPER(a2),CrashTop	; (the stack it had)
	lea	CrashStack,a0		; this stack is its now (Exec checks)
	move.l	a0,TC_SPLOWER(a2)
	lea	CRASH_STACK(a0),a0
	move.l	a0,TC_SPUPPER(a2)
	lea	CrashText,a0
	move.l	a0,CrashEnd
	; the time
	lea	CrashDT,a0
	move.l	a0,d1
	move.l	CrashDos,d0		; (DOS opened for this: its base in G
	bne.s	.dos			;  may be what is broken)
	lea	DosName(pc),a1
	moveq	#36,d0
	jsr	_LVOOpenLibrary(a6)
	move.l	d0,CrashDos
	beq	.req
.dos:	move.l	d0,a5			; a5 = DOS
	lea	CrashDT,a0
	move.l	a0,d1
	jsr	_LVODateStamp(a5)
	lea	CrashDT,a0
	clr.b	dat_Format(a0)		; FORMAT_DOS
	lea	CrashDay,a1
	move.l	a1,dat_StrDay(a0)
	lea	CrashDate,a1
	move.l	a1,dat_StrDate(a0)
	lea	CrashTime,a1
	move.l	a1,dat_StrTime(a0)
	move.l	a0,d1
	jsr	_LVODateToStr(a5)
	lea	CrashArgs,a0		; heading
	move.l	#BUILD_ID,(a0)+
	lea	CrashDate,a1
	move.l	a1,(a0)+
	lea	CrashTime,a1
	move.l	a1,(a0)+
	move.l	LN_NAME(a2),(a0)+
	lea	FmtHead(pc),a0
	lea	CrashArgs,a1
	bsr	Fmt
	; the error
	move.l	CrashTrapNo,d0
	moveq	#0,d1
	cmp.l	#11,d0
	bhi.s	.en
	move.b	ErrNames(pc,d0.l),d1
.en:	lea	ErrText(pc),a0
	add.l	d1,a0
	lea	CrashArgs,a1
	bset	#31,d0
	move.l	d0,(a1)+
	move.l	a0,(a1)+
	lea	FmtErr(pc),a0
	lea	CrashArgs,a1
	bsr	Fmt
	lea	CrashArgs,a1		; PC
	move.l	CrashPC,d0
	move.l	d0,(a1)
	lea	FmtPC(pc),a0
	bsr	Fmt
	move.l	CrashPC,d0
	bsr	InCode
	lea	CrashArgs,a1
	moveq	#0,d0
	move.w	CrashSR,d0
	move.l	d0,(a1)+
	move.w	CrashFmt,d0
	move.l	d0,(a1)+
	move.l	CrashFault,(a1)+
	lea	FmtSR(pc),a0
	lea	CrashArgs,a1
	bsr	Fmt
	lea	FmtD(pc),a0		; registers
	lea	CrashRegs,a1
	bsr	Fmt
	lea	FmtA(pc),a0
	lea	CrashRegs+8*4,a1
	bsr	Fmt
	lea	CrashArgs,a1		; Velox's code
	move.l	CrashCode,(a1)+
	move.l	CrashSize,(a1)+
	lea	FmtCode(pc),a0
	lea	CrashArgs,a1
	bsr	Fmt
	; the calls it was in: the stack's values in Velox's code
	lea	FmtCalls(pc),a0
	bsr	Fmt
	move.l	CrashRegs+15*4,d2	; d2 = the stack
	btst	#0,d2
	bne.s	.sd
	move.l	d2,a1
	jsr	_LVOTypeOfMem(a6)
	tst.l	d0
	beq.s	.sd
	move.l	CrashTop,d3		; to its top, CRASH_SCAN longs at most
	sub.l	d2,d3
	bls.s	.sd
	cmp.l	#CRASH_SCAN*4,d3
	bls.s	.sl
	move.l	#CRASH_SCAN*4,d3
.sl:	lsr.l	#2,d3
	move.l	d2,a3
	bra.s	.se
.sc:	move.l	(a3)+,d0
	bsr	InCode
.se:	dbf	d3,.sc
.sd:	lea	FmtNL(pc),a0
	bsr	Fmt
	; the code at the PC
	move.l	CrashPC,d0
	btst	#0,d0
	bne.s	.np
	move.l	d0,a1
	jsr	_LVOTypeOfMem(a6)
	tst.l	d0
	beq.s	.np
	move.l	CrashPC,a0
	lea	CrashArgs,a1
	moveq	#4-1,d1
.pw:	moveq	#0,d0
	move.w	(a0)+,d0
	move.l	d0,(a1)+
	dbf	d1,.pw
	lea	FmtOp(pc),a0
	lea	CrashArgs,a1
	bsr	Fmt
.np:	lea	CrashArgs,a1		; the page
	lea	g_PageUrl(a4),a0
	clr.b	URL_MAX-1(a0)
	move.l	a0,(a1)
	lea	FmtPage(pc),a0
	bsr	Fmt
	; into the file (added at its end)
	move.l	#CrashPath,d1
	move.l	#MODE_READWRITE,d2
	jsr	_LVOOpen(a5)
	move.l	d0,d4
	bne.s	.op
	lea	CrashRam(pc),a0		; (not there: RAM:)
	lea	CrashPath,a1
.rc:	move.b	(a0)+,(a1)+
	bne.s	.rc
	move.l	#CrashPath,d1
	jsr	_LVOOpen(a5)
	move.l	d0,d4
	beq.s	.req
.op:	move.l	d4,d1
	moveq	#0,d2
	moveq	#OFFSET_END,d3
	jsr	_LVOSeek(a5)
	move.l	d4,d1
	move.l	#CrashText,d2
	move.l	CrashEnd,d3
	sub.l	d2,d3
	jsr	_LVOWrite(a5)
	move.l	d4,d1
	jsr	_LVOClose(a5)
	; the requester: Suspend or Reboot
.req:	lea	IntName(pc),a1
	moveq	#36,d0
	jsr	_LVOOpenLibrary(a6)
	tst.l	d0
	beq.s	.wait
	move.l	d0,a6
	lea	CrashArgs,a1
	move.l	CrashTrapNo,d0
	bset	#31,d0
	move.l	d0,(a1)+
	move.l	CrashPC,d0
	sub.l	CrashCode,d0
	move.l	d0,(a1)+
	move.l	#BUILD_ID,(a1)+
	move.l	#CrashPath,(a1)+
	suba.l	a0,a0
	lea	CrashES,a1
	suba.l	a2,a2
	lea	CrashArgs,a3
	jsr	_LVOEasyRequestArgs(a6)
	move.l	4.w,a6
	tst.l	d0
	bne.s	.wait
	jsr	_LVOColdReboot(a6)
.wait:	move.l	4.w,a6
	moveq	#0,d0
	jsr	_LVOWait(a6)
	bra.s	.wait

; Fmt - (CrashReport) RawDoFmt of a0 with the arguments a1, at the end
; of the report
Fmt:	movem.l	a2-a3/a6,-(sp)
	move.l	CrashEnd,a3
	lea	PutCh(pc),a2
	move.l	4.w,a6
	jsr	_LVORawDoFmt(a6)
	move.l	CrashEnd,a0		; (its NUL: the new end)
.e:	tst.b	(a0)+
	bne.s	.e
	subq.l	#1,a0
	move.l	a0,CrashEnd
	movem.l	(sp)+,a2-a3/a6
	rts
PutCh:	lea	CrashText+CRASH_TEXT-1,a1	; (full: no more)
	cmp.l	a1,a3
	bhs.s	.x
	move.b	d0,(a3)+
.x:	rts

; InCode - (CrashReport) if d0 is in Velox's code, " +$offset" added
InCode:	sub.l	CrashCode,d0
	bcs.s	.x
	cmp.l	CrashSize,d0
	bhs.s	.x
	lea	CrashArgs+32,a1
	move.l	d0,(a1)
	lea	FmtOff(pc),a0
	bra	Fmt
.x:	rts

; the errors' names (by trap number: an offset in ErrText)
ErrNames:	dc.b	0,0,ErrBus-ErrText,ErrAddr-ErrText,ErrIll-ErrText
		dc.b	ErrDiv-ErrText,ErrChk-ErrText,ErrTrapV-ErrText
		dc.b	ErrPriv-ErrText,ErrTrace-ErrText,ErrA-ErrText
		dc.b	ErrF-ErrText
ErrText:	dc.b	"exception",0
ErrBus:		dc.b	"bus error",0
ErrAddr:	dc.b	"address error",0
ErrIll:		dc.b	"illegal instruction",0
ErrDiv:		dc.b	"division by zero",0
ErrChk:		dc.b	"CHK",0
ErrTrapV:	dc.b	"TRAPV",0
ErrPriv:	dc.b	"privilege violation",0
ErrTrace:	dc.b	"trace",0
ErrA:		dc.b	"line A instruction",0
ErrF:		dc.b	"line F instruction",0

FmtHead:	dc.b	10,"Velox "
		VERSION_STR
		dc.b	" ("
		VERSION_DATE
		dc.b	", build %08lx) crashed on %s at %s, process %s",10,0
FmtErr:		dc.b	"Error #%08lx (%s)",10,0
FmtPC:		dc.b	"PC %08lx",0
FmtSR:		dc.b	"  SR %04lx  frame %04lx  fault address %08lx",10,0
FmtD:		dc.b	"D0-D7 %08lx %08lx %08lx %08lx %08lx %08lx %08lx %08lx",10,0
FmtA:		dc.b	"A0-A7 %08lx %08lx %08lx %08lx %08lx %08lx %08lx %08lx",10,0
FmtCode:	dc.b	"Velox's code at %08lx, %ld bytes",10,0
FmtCalls:	dc.b	"In the code on the stack (calls):",0
FmtOff:		dc.b	" +$%lx",0
FmtNL:		dc.b	10,0
FmtOp:		dc.b	"At the PC: %04lx %04lx %04lx %04lx",10,0
FmtPage:	dc.b	"Page: %s",10,0
DosName:	dc.b	"dos.library",0
IntName:	dc.b	"intuition.library",0
CrashName:	dc.b	"Velox.crash",0
CrashRam:	dc.b	"RAM:Velox.crash",0
EsTitle:	dc.b	"Velox",0
EsText:		dc.b	"Velox has crashed (error #%08lx at +$%lx,",10
		dc.b	"build %08lx).",10
		dc.b	"A report was added to",10,"%s",0
EsGads:		dc.b	"Suspend|Reboot",0
	even

	section	data,data
CrashES:	dc.l	EasyStruct_SIZEOF,0,EsTitle,EsText,EsGads

	section	bss,bss
CrashSlots:	ds.l	2*CRASH_SLOTS	; task, its own handler
CrashBusy:	ds.b	1
	even
CrashCode:	ds.l	1		; Velox's code: start, bytes
CrashSize:	ds.l	1
CrashDos:	ds.l	1
CrashRegs:	ds.l	16		; D0-D7, A0-A6, USP
CrashTrapNo:	ds.l	1
CrashPC:	ds.l	1
CrashFault:	ds.l	1
CrashTop:	ds.l	1		; the top of the stack it had
CrashEnd:	ds.l	1		; the report's end
CrashArgs:	ds.l	12
CrashSR:	ds.w	1
CrashFmt:	ds.w	1
CrashDT:	ds.b	dat_SIZEOF
CrashDay:	ds.b	16
CrashDate:	ds.b	16
CrashTime:	ds.b	16
CrashPath:	ds.b	256
CrashText:	ds.b	CRASH_TEXT
CrashStack:	ds.b	CRASH_STACK
