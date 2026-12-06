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
; where the report went and the gist of it (to be copied down if no
; file could be written).  The report is made in steps (CrashStage): a
; crash in one (memory already broken, as the crash may have left it)
; is noted and the next step is done (CrashResume); a third crash goes
; to what the process had (DOS's requester).  The main process has it
; from its first instruction to its last (Start).
;

	include	"velox.i"
	include	"exec/execbase.i"
	include	"buildid.i"
	include	"dos/datetime.i"
	include	"exec/tasks.i"

	xdef	CrashInit,CrashDir,CrashExit,CrashHere,CrashBye,CrashTestN
	xref	G

CRASH_SLOTS	equ	4		; processes: main, decoder, TLS, spare
CRASH_STACK	equ	4096
CRASH_TEXT	equ	3072
CRASH_SCAN	equ	256		; stack longs looked through for calls
REQ_CALLS	equ	64		; the calls in the requester: bytes

	section	code,code

;--------------------------------------------------------------------
; CrashInit - (Start, first) Velox's code (a0 = its start), reports to
; RAM: until CrashDir, and this process reporting
;--------------------------------------------------------------------
CrashInit:
	move.l	a0,CrashCode
	move.l	-8(a0),d0		; (the segment's length, its 8 bytes in)
	subq.l	#8,d0
	cmp.l	#4<<20,d0		; (not a segment: no offsets)
	bls.s	.cs
	moveq	#0,d0
.cs:	move.l	d0,CrashSize
	bsr.s	RamPath
	bra.s	CrashHere

; RamPath - reports to RAM:Velox.crash
RamPath:
	lea	CrashRam(pc),a0
	lea	CrashPath,a1
.c:	move.b	(a0)+,(a1)+
	bne.s	.c
	rts

;--------------------------------------------------------------------
; CrashDir - (Main, DOS open) reports to Velox's drawer
;--------------------------------------------------------------------
CrashDir:
	movem.l	d2-d3,-(sp)
	DOS	GetProgramDir
	move.l	d0,d1
	beq.s	.x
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
	bne.s	.x
.ram:	bsr.s	RamPath
.x:	movem.l	(sp)+,d2-d3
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
; in user mode.  A crash in the report: noted, the frame replaced by
; one that goes on in CrashResume
;--------------------------------------------------------------------
CrashTrap:
	tst.b	CrashBusy
	bne.s	.again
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
.nf:	lea	CrashReport(pc),a0
.out:	moveq	#0,d1
	move.b	FrameSize(pc,d0.w),d1
	add.l	d1,sp			; the frame gone
	clr.w	-(sp)			; format 0: to a0, user mode
	move.l	a0,-(sp)
	clr.w	-(sp)
	rte
.again:	cmp.b	#2,CrashNest		; a crash in the report (two at most)
	bhs.s	.chain
	addq.b	#1,CrashNest
	move.l	(sp)+,CrashNestNo
	move.l	2(sp),CrashNestPC
	moveq	#0,d0
	move.w	6(sp),d0
	lsr.w	#8,d0
	lsr.w	#4,d0
	lea	CrashResume(pc),a0
	bra.s	.out
.chain:	subq.l	#4,sp			; (more: the process's own handler,
	movem.l	d0-d1/a0,-(sp)		;  as Exec calls it)
	move.l	4.w,a0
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
; stack) the report, in steps (CrashStage): 1 made in memory, 2 the
; time, 3 added to Velox.crash, 4 the requester (Suspend waits for
; ever, Reboot reboots)
;--------------------------------------------------------------------
CrashReport:
	lea	CrashStack+CRASH_STACK,sp
	move.l	4.w,a6
	suba.l	a1,a1
	jsr	_LVOFindTask(a6)
	move.l	d0,a0
	move.l	TC_SPUPPER(a0),CrashTop	; (the stack it had)
	move.l	TC_SPLOWER(a0),CrashLow
	bsr	OwnStack
	lea	CrashText,a0
	move.l	a0,CrashEnd
	move.b	#1,CrashStage		; 1: in memory (no DOS)
	lea	CrashArgs,a1		; heading
	move.l	#BUILD_ID,(a1)
	lea	FmtHead(pc),a0
	bsr	Fmt
	move.l	LN_NAME(a2),d0		; the process: its command's name if
	lea	FmtName(pc),a0		; it has one (as DOS's requester)
	cmp.b	#NT_PROCESS,LN_TYPE(a2)
	bne.s	.hn
	move.l	pr_CLI(a2),d1
	beq.s	.hn
	lsl.l	#2,d1
	move.l	d1,a1
	move.l	cli_CommandName(a1),d1
	beq.s	.hn
	move.l	d1,d0
	lea	FmtNameB(pc),a0
.hn:	lea	CrashArgs,a1
	move.l	d0,(a1)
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
	; the calls it was in: the stack's values in Velox's code (as far
	; as there is memory)
	lea	FmtCalls(pc),a0
	bsr	Fmt
	move.l	CrashEnd,CrashCallsAt
	move.l	CrashRegs+15*4,d2	; d2 = the stack
	btst	#0,d2
	bne.s	.sd
	move.l	CrashTop,d3		; to its top, CRASH_SCAN longs at most
	sub.l	d2,d3
	bls.s	.sd
	cmp.l	#CRASH_SCAN*4,d3
	bls.s	.sl
	move.l	#CRASH_SCAN*4,d3
.sl:	lsr.l	#2,d3
	move.l	d2,a3
	bra.s	.se
.sc:	move.l	a3,a1
	jsr	_LVOTypeOfMem(a6)
	tst.l	d0
	beq.s	.sd
	move.l	(a3)+,d0
	bsr	InCode
.se:	dbf	d3,.sc
.sd:	move.l	CrashCallsAt,a0		; (the first of them: the requester's)
	lea	CrashReqCalls,a1
	moveq	#REQ_CALLS-2,d0
.cc:	move.b	(a0)+,(a1)+
	dbeq	d0,.cc
	clr.b	(a1)
	lea	FmtNL(pc),a0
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
	cmp.b	#2,CrashTestN		; (tests: a crash here)
	bne.s	Step2
	illegal

; 2: the time
Step2:	move.b	#2,CrashStage
	move.l	CrashDos,d0		; (DOS opened for this: its base in G
	bne.s	.dos			;  may be what is broken)
	lea	DosName(pc),a1
	moveq	#36,d0
	jsr	_LVOOpenLibrary(a6)
	move.l	d0,CrashDos
	beq.s	Step3
.dos:	move.l	d0,a5
	lea	CrashDT,a0
	move.l	a0,d1
	jsr	_LVODateStamp(a5)
	lea	CrashDT,a0
	clr.b	dat_Format(a0)		; FORMAT_DOS
	clr.b	dat_Flags(a0)
	lea	CrashDate,a1
	move.l	a1,dat_StrDate(a0)
	lea	CrashTime,a1
	move.l	a1,dat_StrTime(a0)
	clr.l	dat_StrDay(a0)
	move.l	a0,d1
	jsr	_LVODateToStr(a5)
	lea	CrashArgs,a0
	lea	CrashDate,a1
	move.l	a1,(a0)+
	lea	CrashTime,a1
	move.l	a1,(a0)+
	lea	FmtWhen(pc),a0
	lea	CrashArgs,a1
	bsr	Fmt

; 3: added to the file
Step3:	move.b	#3,CrashStage
	cmp.b	#3,CrashTestN		; (tests: a crash here)
	bne.s	.t
	illegal
.t:	move.l	CrashDos,d0
	beq.s	Step4
	move.l	d0,a5
	move.l	#CrashPath,d1
	move.l	#MODE_READWRITE,d2
	jsr	_LVOOpen(a5)
	move.l	d0,d4
	bne.s	.op
	bsr	RamPath			; (not there: RAM:)
	move.l	#CrashPath,d1
	move.l	#MODE_READWRITE,d2
	jsr	_LVOOpen(a5)
	move.l	d0,d4
	beq.s	Step4
.op:	move.l	d4,d1
	moveq	#0,d2
	moveq	#OFFSET_END,d3
	jsr	_LVOSeek(a5)
	move.l	d4,d1
	move.l	#CrashText,d2
	move.l	CrashEnd,d3
	sub.l	d2,d3
	jsr	_LVOWrite(a5)
	cmp.l	d3,d0
	bne.s	.cl
	st	CrashSaved
.cl:	move.l	d4,d1
	jsr	_LVOClose(a5)

; 4: the requester: Suspend or Reboot
Step4:	move.b	#4,CrashStage
	lea	IntName(pc),a1
	moveq	#36,d0
	jsr	_LVOOpenLibrary(a6)
	tst.l	d0
	beq.s	StepWait
	move.l	d0,a6
	tst.b	CrashSaved		; (no file: the requester has it all)
	bne.s	.sv
	move.l	#EsTextNo,CrashES+12	; (es_TextFormat)
.sv:	lea	CrashArgs,a1
	move.l	CrashTrapNo,d0
	bset	#31,d0
	move.l	d0,(a1)+
	move.l	CrashPC,d0
	sub.l	CrashCode,d0
	move.l	d0,(a1)+
	move.l	#BUILD_ID,(a1)+
	move.l	#CrashReqCalls,(a1)+
	move.l	#CrashPath,(a1)+
	suba.l	a0,a0
	lea	CrashES,a1
	suba.l	a2,a2
	lea	CrashArgs,a3
	tst.b	CrashTestN
	bne.s	TestReq
	jsr	_LVOEasyRequestArgs(a6)
	move.l	4.w,a6
	tst.l	d0
	bne.s	StepWait
	jsr	_LVOColdReboot(a6)
StepWait:
	move.l	4.w,a6
	moveq	#0,d0
	jsr	_LVOWait(a6)
	bra.s	StepWait

;--------------------------------------------------------------------
; CrashResume - (user mode, after a crash in the report) that noted,
; the next step done; after one in the requester, Exec's alert
;--------------------------------------------------------------------
CrashResume:
	lea	CrashStack+CRASH_STACK,sp
	bsr.s	OwnStack
	lea	CrashArgs,a1
	move.l	CrashNestNo,d0
	bset	#31,d0
	move.l	d0,(a1)+
	move.l	CrashNestPC,(a1)+
	moveq	#0,d0
	move.b	CrashStage,d0
	move.l	d0,(a1)+
	lea	FmtNest(pc),a0
	lea	CrashArgs,a1
	bsr	Fmt
	move.b	CrashStage,d0
	cmp.b	#2,d0
	blo	Step2
	beq	Step3
	cmp.b	#3,d0
	beq	Step4
	move.l	CrashTrapNo,d7		; (recoverable: it returns)
	jsr	_LVOAlert(a6)
	bra.s	StepWait

; TestReq - (tests, Velox/CrashTest: intuition in a6, the requester's
; arguments set) the requester shown 10 s, then the process goes on
; after its crash (TestGoOn), so no crashed Velox is left
TestReq:
	moveq	#0,d0
	jsr	_LVOBuildEasyRequestArgs(a6)
	move.l	d0,d7
	move.l	CrashDos,d0
	beq.s	.d
	move.l	d0,a5
	move.l	#10*50,d1
	jsr	_LVODelay(a5)
.d:	cmp.l	#1,d7
	bls.s	TestGoOn
	move.l	d7,a0
	jsr	_LVOFreeSysRequest(a6)
; TestGoOn - the process's stack, registers and flags back: on after the
; (illegal) instruction it crashed on
TestGoOn:
	move.l	4.w,a6
	suba.l	a1,a1
	jsr	_LVOFindTask(a6)
	move.l	d0,a0
	move.l	CrashLow,TC_SPLOWER(a0)
	move.l	CrashTop,TC_SPUPPER(a0)
	clr.b	CrashBusy
	clr.b	CrashNest
	lea	CrashRegs,a0
	movem.l	(a0),d0-d7/a0-a6
	move.l	CrashRegs+15*4,sp
	move.l	CrashPC,-(sp)
	addq.l	#2,(sp)
	rts

; OwnStack - a4 = G, a6 = Exec, a2 = this task, its stack CrashStack
; (Exec checks the bounds)
OwnStack:
	lea	G,a4
	move.l	4.w,a6
	suba.l	a1,a1
	jsr	_LVOFindTask(a6)
	move.l	d0,a2
	lea	CrashStack,a0
	move.l	a0,TC_SPLOWER(a2)
	lea	CRASH_STACK(a0),a0
	move.l	a0,TC_SPUPPER(a2)
	rts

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
		dc.b	", build %08lx) crashed, process ",0
FmtName:	dc.b	"%s",10,0
FmtNameB:	dc.b	"%b",10,0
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
FmtWhen:	dc.b	"At %s %s",10,0
FmtNest:	dc.b	"(The report crashed too: error #%08lx at %08lx, step %ld)",10,0
DosName:	dc.b	"dos.library",0
IntName:	dc.b	"intuition.library",0
CrashName:	dc.b	"Velox.crash",0
CrashRam:	dc.b	"RAM:Velox.crash",0
EsTitle:	dc.b	"Velox",0
EsText:		dc.b	"Velox has crashed (error #%08lx at +$%lx,",10
		dc.b	"build %08lx).",10
		dc.b	"Calls:%s",10
		dc.b	"A report was added to",10,"%s",0
EsTextNo:	dc.b	"Velox has crashed (error #%08lx at +$%lx,",10
		dc.b	"build %08lx).",10
		dc.b	"Calls:%s",10
		dc.b	"No report could be written: please note these.",0
EsGads:		dc.b	"Suspend|Reboot",0
	even

	section	data,data
CrashES:	dc.l	EasyStruct_SIZEOF,0,EsTitle,EsText,EsGads

	section	bss,bss
CrashSlots:	ds.l	2*CRASH_SLOTS	; task, its own handler
CrashBusy:	ds.b	1
CrashNest:	ds.b	1		; crashes in the report
CrashStage:	ds.b	1		; its step
CrashSaved:	ds.b	1		; the file written
CrashTestN:	ds.b	1		; (tests: Velox/CrashTest)
	even
CrashCode:	ds.l	1		; Velox's code: start, bytes
CrashSize:	ds.l	1
CrashDos:	ds.l	1
CrashRegs:	ds.l	16		; D0-D7, A0-A6, USP
CrashTrapNo:	ds.l	1
CrashPC:	ds.l	1
CrashFault:	ds.l	1
CrashTop:	ds.l	1		; the top of the stack it had
CrashLow:	ds.l	1		; ... its bottom
CrashEnd:	ds.l	1		; the report's end
CrashCallsAt:	ds.l	1		; its calls
CrashNestNo:	ds.l	1		; a crash in the report: its error,
CrashNestPC:	ds.l	1		; ... where
CrashReqCalls:	ds.b	REQ_CALLS	; the calls, for the requester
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
