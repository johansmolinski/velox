;
; eatmem.s - take fast memory away, for the low memory tests
;
;   eatmem KB      leaves KB kilobytes of fast memory free
;   eatmem +KB     takes KB kilobytes of it (another program's)
;
; Allocates fast memory, then waits for Ctrl-C and gives it all back.
; Run it in the background (Run >NIL: eatmem 3000) and Break it when
; done.
;

	include	"exec/types.i"
	include	"exec/memory.i"
	include	"dos/dos.i"
	include	"lvo/exec_lib.i"

CALLEXEC MACRO
	move.l	4.w,a6
	jsr	_LVO\1(a6)
	ENDM

	section	code,code

; d7 = bytes to leave free (d6 = 0) or to take (d6 = 1), a2 = the
; blocks taken (a list: next, size)
Start:
	movem.l	d2-d7/a2-a6,-(sp)
	moveq	#0,d7			; the argument: decimal KB
	moveq	#0,d6
.num:	tst.l	d0
	beq.s	.go
	subq.l	#1,d0
	moveq	#0,d1
	move.b	(a0)+,d1
	cmp.b	#'+',d1
	bne.s	.dig
	moveq	#1,d6
.dig:	sub.b	#'0',d1
	cmp.b	#9,d1
	bhi.s	.num
	mulu.l	#10,d7
	add.l	d1,d7
	bra.s	.num
.go:	moveq	#10,d0
	lsl.l	d0,d7			; KB -> bytes
	sub.l	a2,a2
	tst.l	d6
	beq.s	.take
	move.l	#MEMF_FAST,d1		; +KB: leave what is free less that
	CALLEXEC AvailMem
	sub.l	d7,d0
	bls.s	.wait
	move.l	d0,d7
.take:	move.l	#MEMF_FAST,d1		; free now
	CALLEXEC AvailMem
	sub.l	d7,d0
	bls.s	.wait			; (only that much left)
	move.l	d0,d2			; d2 = still to take
	move.l	#MEMF_FAST|MEMF_LARGEST,d1
	CALLEXEC AvailMem
	cmp.l	d2,d0
	bhs.s	.sz
	move.l	d0,d2			; (no more than the largest block)
.sz:	and.l	#-8,d2
	cmp.l	#64,d2
	blo.s	.wait			; (only crumbs left)
	move.l	d2,d0
	move.l	#MEMF_FAST,d1
	CALLEXEC AllocMem
	tst.l	d0
	beq.s	.wait
	move.l	d0,a0
	move.l	a2,(a0)
	move.l	d2,4(a0)
	move.l	a0,a2
	bra.s	.take
.wait:	move.l	#SIGBREAKF_CTRL_C,d0
	CALLEXEC Wait
.free:	move.l	a2,d0
	beq.s	.x
	move.l	d0,a1
	move.l	(a1),a2
	move.l	4(a1),d0
	CALLEXEC FreeMem
	bra.s	.free
.x:	moveq	#0,d0
	movem.l	(sp)+,d2-d7/a2-a6
	rts
