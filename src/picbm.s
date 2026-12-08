;
; picbm.s - decoded images (ARGB, pic.s) to bitmaps like the screen's
;
; The screen gets a colour cube of pens (L levels of red, green and
; blue, L by its depth: 2 to 6), obtained once (PalInit).  Images are
; scaled (nearest pixel) and dithered with a 4x4 ordered dither through
; tables: a pixel's index is DitTab[R][row][column][red] + ...[green] +
; ...[blue], and g_PalMap[index] its pen.  The screen's other shared
; pens are taken too, and pixels are dithered to all the colours Velox
; holds (PalScreen): the index is the dithered colour in 15 bits, and
; g_PalMap the nearest of those colours for each, found when first
; needed (PalFill).  (Without the memory for that, the index is that of
; a cube colour.)  The fifth row of the tables has no thresholds, only
; the nearest colour: for all by default (DITHERING=off), for
; backgrounds with DITHERING=img (text on a dithered background is hard
; to read), for none with DITHERING=all.
; Pixels less than half opaque are left out by a mask plane.
;
; PicToBitMap runs in the image decoder process (img.s); PalInit and
; PalFree in Velox's own.
;

	include	"velox.i"
	include	"graphics/gfx.i"
	include	"graphics/view.i"

	xdef	PalInit,PalFree,PicToBitMap,PicFromCache,PbmKeepFree
	IFD	PROFILE
	xref	ProfRead
	ENDC
	xref	PicAlloc,PicFreeMem,LogEvent,MemVec

DIT_CH		equ	5*4*256		; one channel: 4 rows (and the plain
					; one), 4 columns (words)
; PalScreen's block: the map (a pen for each colour in 15 bits, -1 not
; found yet); the weighted squares of differences in each channel
; (-TABH..TABH, times 256: the pen goes in the low byte); for each
; channel, each of the 8 cells along it and each value, the weighted
; squares of its least and greatest difference from the cell's points;
; PalFill's working space.  The weights: red 3, green 4, blue 2
TABH		equ	256
TABN		equ	2*TABH+1
BL_MAP		equ	0
BL_TR		equ	65536
BL_TG		equ	BL_TR+TABN*4
BL_TB		equ	BL_TG+TABN*4
BL_MM		equ	BL_TB+TABN*4	; 3 * 8 * 256 * (least, greatest)
BL_MIN		equ	BL_MM+3*8*256*8	; each colour's least distance
BL_BEST		equ	BL_MIN+256*4	; each point's: distance << 8 | pen
BL_CAND		equ	BL_BEST+64*4	; the colours that can be nearest
BL_SIZE		equ	BL_CAND+256
TRUE_DEPTH	equ	15		; this deep and more: true colour
; cybergraphics.library (CyberGraphX, Picasso96), not in the NDK
_LVOWritePixelArray	equ	-126
RECTFMT_ARGB		equ	2

	section	code,code

;--------------------------------------------------------------------
; PalInit - the colour cube and the dither tables for the screen
; (once; Velox's process)
;--------------------------------------------------------------------
PalInit:
	tst.l	g_PalReady(a4)
	bne	.x
	movem.l	d2-d7/a2,-(sp)
	move.l	g_Screen(a4),a0
	move.l	sc_RastPort+rp_BitMap(a0),a0
	move.l	a0,g_PalFriend(a4)
	moveq	#BMA_DEPTH,d1
	GFX	GetBitMapAttr
	move.l	d0,g_PalDepth(a4)
	clr.l	g_PalCount(a4)
	cmp.l	#TRUE_DEPTH,d0		; 15 bits and more: no dithering, the
	blo.s	.pens			; colours as they are (WritePixelArray)
	lea	CgxName(pc),a1
	moveq	#41,d0
	EXEC	OpenLibrary
	move.l	d0,g_CgxBase(a4)
	bne	.ready			; (without it: pens after all)
	move.l	g_PalDepth(a4),d0
.pens:	move.l	d0,-(sp)		; a native screen: bitmaps of their
	move.l	g_PalFriend(a4),a0	; own, not like its (interleaved, or
	moveq	#BMA_FLAGS,d1		; rows aligned for AGA): a mask's rows
	GFX	GetBitMapAttr		; must be those of the bitmap's planes
	and.l	#BMF_STANDARD,d0	; (BltMaskBitMapRastPort)
	beq.s	.fr
	clr.l	g_PalFriend(a4)
.fr:	movem.l	(sp)+,d0
	cmp.l	#8,d0
	bls.s	.d
	moveq	#8,d0
.d:	moveq	#0,d7
	move.b	Levels(pc,d0.l),d7	; d7 = L
	move.l	d7,g_PalLevels(a4)
	clr.l	g_PalXCount(a4)
	clr.l	g_PalN(a4)
	lea	g_CubeW(a4),a0
	move.l	a0,g_PalMap(a4)
	; the pens: red slowest
	lea	g_Cube(a4),a2
	moveq	#0,d4			; red level
.r:	moveq	#0,d5			; green
.g:	moveq	#0,d6			; blue
.b:	move.l	d4,d0
	bsr	Level32
	move.l	d0,d1
	move.l	d5,d0
	bsr	Level32
	move.l	d0,d2
	move.l	d6,d0
	bsr	Level32
	move.l	d0,d3
	move.l	d1,-(sp)
	move.l	g_ColorMap(a4),a0
	lea	ExactTags(pc),a1
	move.l	(sp)+,d1
	GFX	ObtainBestPenA
	tst.l	d0
	bpl.s	.pen
	moveq	#1,d0			; (none: should not happen)
.pen:	move.b	d0,(a2)+
	addq.l	#1,d6
	cmp.l	d7,d6
	blo.s	.b
	addq.l	#1,d5
	cmp.l	d7,d5
	blo.s	.g
	addq.l	#1,d4
	cmp.l	d7,d4
	blo.s	.r
	move.l	d7,d0
	mulu.w	d7,d0
	mulu.w	d7,d0
	move.l	d0,g_PalCount(a4)
	lea	g_Cube(a4),a0		; the map of the cube: its pens
	lea	g_CubeW(a4),a1
	subq.l	#1,d0
	moveq	#0,d1
.cw:	move.b	(a0)+,d1
	move.w	d1,(a1)+
	dbf	d0,.cw
	bsr	PalScreen		; the screen's colours (or the cube's)
	bne	.tabd
	; the dither tables: level = (v * (L-1) + threshold) >> 8,
	; times L*L (red), L (green), 1 (blue); row 4: threshold 128,
	; the nearest level
	lea	g_DitTab(a4),a2
	moveq	#3-1,d6			; channels
	move.l	d7,d5
	mulu.w	d7,d5			; d5 = multiplier: L*L, L, 1
.ch:	lea	Thresh(pc),a1
	moveq	#20-1,d4		; rows and columns
.pos:	moveq	#0,d3
	move.b	(a1)+,d3		; d3 = threshold
	moveq	#0,d2			; value
.v:	move.l	d7,d0
	subq.l	#1,d0
	mulu.w	d2,d0
	add.l	d3,d0
	lsr.l	#8,d0
	mulu.w	d5,d0
	move.w	d0,(a2)+
	addq.l	#1,d2
	cmp.w	#256,d2
	blo.s	.v
	dbf	d4,.pos
	divu.w	d7,d5
	dbf	d6,.ch
.tabd:	lea	LogPalCube(pc),a0	; (palcube N / palette N: colours)
	move.l	g_PalCount(a4),d0
	move.l	g_PalN(a4),d1
	beq.s	.lg
	lea	LogPal(pc),a0
	move.l	d1,d0
.lg:	suba.l	a1,a1
	jsr	LogEvent
	; c2p: each pen's bits spread to the bottom of a byte a plane
	lea	g_C2pLo(a4),a0		; (planes 0-3, then 4-7)
	moveq	#0,d1			; pen
.c2:	moveq	#0,d0
	moveq	#0,d2
	moveq	#3,d3			; planes 3..0, 7..4
.c3:	lsl.l	#8,d0
	lsl.l	#8,d2
	btst	d3,d1
	beq.s	.c4
	addq.l	#1,d0
.c4:	addq.l	#4,d3
	btst	d3,d1
	beq.s	.c5
	addq.l	#1,d2
.c5:	subq.l	#5,d3
	bpl.s	.c3
	move.l	d0,(a0,d1.l*4)
	move.l	d2,1024(a0,d1.l*4)
	addq.l	#1,d1
	cmp.w	#256,d1
	blo.s	.c2
	; the colours' signature (for images in the disk cache): the pens of
	; the cube and the depth, or ARGB on screens of 15 bits and more
	; (with the screen's colours: those, and their pens)
	move.l	#'ARGB',d0
	tst.l	g_CgxBase(a4)
	bne.s	.sig
	move.l	g_PalDepth(a4),d0
	move.l	g_PalN(a4),d1
	beq.s	.sc
	lea	g_PalList(a4),a0
	eor.l	#'PALS',d0
.sp:	mulu.l	#$01000193,d0
	move.l	(a0)+,d2
	eor.l	d2,d0
	subq.l	#1,d1
	bne.s	.sp
	bra.s	.sig
.sc:	lea	g_Cube(a4),a0
	move.l	g_PalCount(a4),d1
	bra.s	.se
.sl:	mulu.l	#$01000193,d0
	moveq	#0,d2
	move.b	(a0)+,d2
	eor.l	d2,d0
.se:	dbf	d1,.sl
.sig:	move.l	g_Dither(a4),d1		; (and the dithering)
	ror.l	#8,d1
	eor.l	d1,d0
	move.l	d0,g_PalSig(a4)
.ready:	moveq	#1,d0
	move.l	d0,g_PalReady(a4)
	movem.l	(sp)+,d2-d7/a2
.x:	rts

; Level32 - level d0 of L (d7) as a 32-bit colour value
; Out: d0 (d1 kept)
Level32:
	move.l	d1,-(sp)
	mulu.w	#255,d0
	move.l	d7,d1
	subq.l	#1,d1
	divu.w	d1,d0
	and.l	#$ff,d0
	mulu.l	#$01010101,d0
	movem.l	(sp)+,d1
	rts

; levels of the cube by screen depth
Levels:	dc.b	2,2,2,2,3,3,4,5,6
; thresholds: the 4x4 Bayer matrix (b * 16 + 8), then none (128)
Thresh:	dc.b	8,136,40,168, 200,72,232,104, 56,184,24,152, 248,120,216,88
	dc.b	128,128,128,128
	even
; (exactly: a free pen for each colour while there are, not one near
; enough, which left the cube 35 colours short on an empty screen)
ExactTags:	dc.l	OBP_Precision,PRECISION_EXACT,TAG_DONE
LogPalCube:	dc.b	"palcube",0
LogPal:		dc.b	"palette",0
	even

;--------------------------------------------------------------------
; PalScreen - (PalInit, after the cube) dither to the colours of all
; the pens Velox can hold: the cube's, and each of the screen's pens
; that is shared (ObtainBestPen of its own colour, exactly, gives it,
; while the free pens are held: none is taken for it); their map (none
; found yet, PalFill) and the dither tables for them: a pixel's 15-bit
; colour after the threshold, as large as the colours' spacing
; Out: d0 = 0 without the memory (the cube's tables then) (CCR set)
;--------------------------------------------------------------------
PalScreen:
	movem.l	d2-d7/a2-a3/a5,-(sp)
	lea	-304(sp),sp		; 0: pens seen (bits), 32: a colour,
	lea	48(sp),a3		; 48: the free pens held meanwhile
.fr:	move.l	g_ColorMap(a4),a0
	moveq	#-1,d0
	moveq	#0,d1
	moveq	#0,d2
	moveq	#0,d3
	moveq	#PENF_EXCLUSIVE|PENF_NO_SETCOLOR,d4
	GFX	ObtainPen
	tst.l	d0
	bmi.s	.frd
	move.b	d0,(a3)+
	lea	304(sp),a0
	cmp.l	a0,a3
	blo.s	.fr
.frd:	moveq	#1,d6
	move.l	g_PalDepth(a4),d0
	cmp.l	#8,d0
	bls.s	.dp
	moveq	#8,d0
.dp:	lsl.l	d0,d6			; d6 = the screen's pens
	moveq	#0,d5			; d5 = pen
	lea	g_PalExtra(a4),a2
.sw:	move.l	g_ColorMap(a4),a0
	move.l	d5,d0
	moveq	#1,d1
	lea	32(sp),a1
	GFX	GetRGB32
	move.l	g_ColorMap(a4),a0
	movem.l	32(sp),d1-d3
	lea	ExactTags(pc),a1
	GFX	ObtainBestPenA
	cmp.l	d5,d0
	beq.s	.own
	tst.l	d0
	bmi.s	.sn
	move.l	g_ColorMap(a4),a0	; another pen: this one is not shared
	GFX	ReleasePen
	bra.s	.sn
.own:	move.b	d0,(a2)+
	addq.l	#1,g_PalXCount(a4)
.sn:	addq.l	#1,d5
	cmp.l	d6,d5
	blo.s	.sw
	lea	48(sp),a2		; the free pens back
	bra.s	.fre
.frl:	move.l	g_ColorMap(a4),a0
	moveq	#0,d0
	move.b	(a2)+,d0
	GFX	ReleasePen
.fre:	cmp.l	a3,a2
	blo.s	.frl
	move.l	sp,a0			; the colours: each pen once
	moveq	#8-1,d0
.bc:	clr.l	(a0)+
	dbf	d0,.bc
	lea	g_PalList(a4),a3
	lea	g_Cube(a4),a2
	move.l	g_PalCount(a4),d4
	bsr.s	PalAdd
	lea	g_PalExtra(a4),a2
	move.l	g_PalXCount(a4),d4
	bsr.s	PalAdd
	move.l	a3,d0
	lea	g_PalList(a4),a0
	sub.l	a0,d0
	lsr.l	#2,d0
	move.l	d0,g_PalN(a4)
	move.l	#BL_SIZE,d0		; the map and the squares
	moveq	#MEMF_ANY,d1
	EXEC	AllocVec
	tst.l	d0
	beq	.fail
	move.l	d0,a5
	move.l	d0,g_PalMap(a4)
	bsr	PalTabs
	move.l	g_PalN(a4),d0		; the spacing: k*k*k colours (k the
	moveq	#2,d1			; most, at least 2) as a cube
.k:	move.l	d1,d2
	addq.l	#1,d2
	move.l	d2,d3
	mulu.w	d2,d3
	mulu.w	d2,d3
	cmp.l	d0,d3
	bhi.s	.kd
	move.l	d2,d1
	bra.s	.k
.kd:	subq.l	#1,d1
	move.l	#255,d7
	divu.w	d1,d7
	and.l	#$ffff,d7		; d7 = 255 / (k-1)
	; the tables: v + (threshold - 128) * spacing / 256, 0..255, its
	; top 5 bits at 10 (red), 5 (green), 0 (blue); row 4: v
	lea	g_DitTab(a4),a2
	moveq	#10,d5
.pch:	lea	Thresh(pc),a1
	moveq	#20-1,d4		; rows and columns
.pps:	moveq	#0,d3
	move.b	(a1)+,d3
	sub.l	#128,d3
	muls.w	d7,d3
	asr.l	#8,d3			; d3 = the offset
	moveq	#0,d2			; value
.pv:	move.l	d2,d0
	add.l	d3,d0
	bpl.s	.p0
	moveq	#0,d0
.p0:	cmp.l	#255,d0
	bls.s	.p1
	move.l	#255,d0
.p1:	lsr.l	#3,d0
	lsl.l	d5,d0
	move.w	d0,(a2)+
	addq.l	#1,d2
	cmp.w	#256,d2
	blo.s	.pv
	dbf	d4,.pps
	subq.l	#5,d5
	bpl.s	.pch
	moveq	#1,d0
.x:	lea	304(sp),sp
	movem.l	(sp)+,d2-d7/a2-a3/a5
	tst.l	d0
	rts
.fail:	clr.l	g_PalN(a4)
	moveq	#0,d0
	bra.s	.x
; PalAdd - (PalScreen) d4 pens at a2 into the list at a3, those not
; in PalScreen's bits yet (its frame: 4 further, past the return
; address); a3 advanced (d4-d5 changed)
PalAdd:	bra.s	.ae
.al:	moveq	#0,d5
	move.b	(a2)+,d5
	bfset	4(sp){d5:1}
	bne.s	.ae
	move.l	g_ColorMap(a4),a0
	move.l	d5,d0
	moveq	#1,d1
	lea	36(sp),a1
	GFX	GetRGB32
	move.l	d5,d0			; pen << 24 | RGB
	lsl.l	#8,d0
	move.b	36(sp),d0
	lsl.l	#8,d0
	move.b	40(sp),d0
	lsl.l	#8,d0
	move.b	44(sp),d0
	move.l	d0,(a3)+
.ae:	dbf	d4,.al
	rts

; PalTabs - (PalScreen) PalScreen's block at a5 made: the map (no pen
; found yet), the squares, and the least and greatest (all registers
; but d0-d1/a0-a1 kept)
PalTabs:
	movem.l	d2-d7/a2-a3,-(sp)
	move.l	a5,a0			; no pen found yet
	move.w	#65536/4-1,d0
	moveq	#-1,d1
.mf:	move.l	d1,(a0)+
	dbf	d0,.mf
	lea	BL_TR(a5),a0		; the squares, times 256
	lea	BL_TG(a5),a1
	lea	BL_TB(a5),a2
	move.l	#-TABH,d2
.sq:	move.w	d2,d0
	muls.w	d2,d0
	lsl.l	#8,d0
	move.l	d0,d1
	add.l	d1,d1
	add.l	d0,d1
	move.l	d1,(a0)+		; red: 3 d * d
	move.l	d0,d1
	lsl.l	#2,d1
	move.l	d1,(a1)+		; green: 4 d * d
	add.l	d0,d0
	move.l	d0,(a2)+		; blue: 2 d * d
	addq.l	#1,d2
	cmp.l	#TABH,d2
	ble.s	.sq
	; least and greatest: channel (weight), cell (its first point
	; c * 32 + 4, its last 24 further), value
	lea	BL_MM(a5),a0
	lea	Weights(pc),a2
	moveq	#3-1,d7
.ch:	move.b	(a2)+,d6		; d6 = weight
	ext.w	d6
	moveq	#4,d5			; d5 = the cell's first point
.cell:	moveq	#0,d4			; d4 = value
.val:	move.l	d4,d2			; d2 = value - first, d3 = - last
	sub.l	d5,d2
	moveq	#-24,d3
	add.l	d2,d3
	move.l	d2,d0			; greatest: the larger of the two
	bpl.s	.g1
	neg.l	d0
.g1:	move.l	d3,d1
	bpl.s	.g2
	neg.l	d1
.g2:	cmp.l	d0,d1
	bls.s	.g3
	exg	d0,d1			; d0 = greatest, d1 = the other
.g3:	tst.l	d2			; least: 0 among the points
	bmi.s	.l1
	tst.l	d3
	bgt.s	.l1
	moveq	#0,d1
.l1:	mulu.w	d1,d1
	mulu.w	d6,d1
	move.l	d1,(a0)+
	mulu.w	d0,d0
	mulu.w	d6,d0
	move.l	d0,(a0)+
	addq.l	#1,d4
	cmp.w	#256,d4
	blo.s	.val
	add.w	#32,d5
	cmp.w	#256,d5
	blo.s	.cell
	dbf	d7,.ch
	movem.l	(sp)+,d2-d7/a2-a3
	rts
Weights:	dc.b	3,4,2
	even

;--------------------------------------------------------------------
; PalFill - (PicToBitMap, the decoder's process) the pens of the cell
; of 4x4x4 colours in 15 bits around index d4.w in PalScreen's map:
; for each, the nearest of the colours in g_PalList (the weighted
; squares of the differences).  Only the colours that can be nearest
; somewhere in the cell are tried: those no farther from its nearest
; point than the colour nearest to all its points is from its farthest
; In: d4.w = index; Out: d0 = its pen (the other registers kept)
;--------------------------------------------------------------------
PalFill:
	movem.l	d1-d7/a0-a3/a5-a6,-(sp)
	lea	-44(sp),sp		; 0: the candidates' end, 4/6/8: the
	move.w	d4,10(sp)		; cell's first red/green/blue, 10:
	move.l	g_PalMap(a4),a5		; the index, 12: red's squares at the
	move.w	d4,d0			; 4 points, 28: green's
	lsr.w	#7,d0
	and.w	#224,d0
	move.w	d0,d1			; (its cell along red: d0 / 32)
	addq.w	#4,d0
	move.w	d0,4(sp)
	lea	BL_MM(a5),a1		; a1-a3: the cell's least and greatest
	lsl.w	#6,d1			; (cell * 256 * 8)
	add.w	d1,a1
	move.w	d4,d0
	lsr.w	#2,d0
	and.w	#224,d0
	move.w	d0,d1
	addq.w	#4,d0
	move.w	d0,6(sp)
	lea	BL_MM+8*256*8(a5),a2
	lsl.w	#6,d1
	add.w	d1,a2
	move.w	d4,d0
	lsl.w	#3,d0
	and.w	#224,d0
	move.w	d0,d1
	addq.w	#4,d0
	move.w	d0,8(sp)
	lea	BL_MM+2*8*256*8(a5),a3
	lsl.w	#6,d1
	add.w	d1,a3
	; each colour's least distance to the cell's points, and the
	; least greatest
	lea	g_PalList(a4),a0
	lea	BL_MIN(a5),a6
	move.l	g_PalN(a4),d5
	move.l	#$7fffffff,d4		; d4 = the least greatest
	moveq	#0,d1
	bra.s	.e1
.l1:	move.l	(a0)+,d0
	move.b	d0,d1			; blue
	move.l	(a3,d1.w*8),d2		; d2 = least, d3 = greatest
	move.l	4(a3,d1.w*8),d3
	lsr.l	#8,d0
	move.b	d0,d1			; green
	add.l	(a2,d1.w*8),d2
	add.l	4(a2,d1.w*8),d3
	lsr.l	#8,d0
	move.b	d0,d1			; red
	add.l	(a1,d1.w*8),d2
	add.l	4(a1,d1.w*8),d3
	move.l	d2,(a6)+
	cmp.l	d4,d3
	bhs.s	.e1
	move.l	d3,d4
.e1:	dbf	d5,.l1
	lea	BL_MIN(a5),a6		; the candidates
	lea	BL_CAND(a5),a0
	move.l	g_PalN(a4),d5
	moveq	#0,d1			; colour
	bra.s	.e2
.l2:	cmp.l	(a6)+,d4
	blo.s	.n2
	move.b	d1,(a0)+
.n2:	addq.w	#1,d1
.e2:	dbf	d5,.l2
	move.l	a0,(sp)
	lea	BL_BEST(a5),a0		; the points: none near yet
	moveq	#64-1,d0
	moveq	#-1,d1
	lsr.l	#1,d1
.bi:	move.l	d1,(a0)+
	dbf	d0,.bi
	; each candidate at each point: its distance << 8 | its pen, the
	; least kept
	lea	g_PalList(a4),a6
	lea	BL_CAND(a5),a0
.c3:	moveq	#0,d1
	move.b	(a0)+,d1
	move.l	(a6,d1.w*4),d0		; pen << 24 | RGB
	move.l	d0,d3			; d3 = pen
	rol.l	#8,d3
	and.l	#$ff,d3
	lea	BL_TB+TABH*4(a5),a1	; blue at the 4 points (with the pen):
	moveq	#0,d1			; d4-d7
	move.b	d0,d1
	sub.w	8(sp),d1
	move.l	(a1,d1.w*4),d4
	add.l	d3,d4
	subq.w	#8,d1
	move.l	(a1,d1.w*4),d5
	add.l	d3,d5
	subq.w	#8,d1
	move.l	(a1,d1.w*4),d6
	add.l	d3,d6
	subq.w	#8,d1
	move.l	(a1,d1.w*4),d7
	add.l	d3,d7
	lea	BL_TG+TABH*4(a5),a1	; green and red at theirs
	lea	28(sp),a2
	move.w	d0,d1
	lsr.w	#8,d1
	sub.w	6(sp),d1
	bsr.s	.four
	lea	BL_TR+TABH*4(a5),a1
	lea	12(sp),a2
	swap	d0
	moveq	#0,d1
	move.b	d0,d1
	sub.w	4(sp),d1
	bsr.s	.four
	lea	BL_BEST(a5),a1
	lea	12(sp),a2		; a2: red's, a3: green's
.ri:	move.l	(a2)+,d3
	lea	28(sp),a3
	moveq	#4-1,d0
.gj:	move.l	d3,d1
	add.l	(a3)+,d1
	move.l	d1,d2
	add.l	d4,d2
	cmp.l	(a1)+,d2
	bhs.s	.b1
	move.l	d2,-4(a1)
.b1:	move.l	d1,d2
	add.l	d5,d2
	cmp.l	(a1)+,d2
	bhs.s	.b2
	move.l	d2,-4(a1)
.b2:	move.l	d1,d2
	add.l	d6,d2
	cmp.l	(a1)+,d2
	bhs.s	.b3
	move.l	d2,-4(a1)
.b3:	move.l	d1,d2
	add.l	d7,d2
	cmp.l	(a1)+,d2
	bhs.s	.b4
	move.l	d2,-4(a1)
.b4:	dbf	d0,.gj
	move.l	a3,d0
	sub.l	a2,d0
	cmp.l	#16,d0
	bne.s	.ri
	cmpa.l	(sp),a0
	blo	.c3
	; the pens into the map
	lea	BL_BEST+3(a5),a1
	move.w	4(sp),d1		; the cell's first index
	lsl.w	#7,d1
	and.w	#$7c00,d1
	move.w	6(sp),d0
	lsl.w	#2,d0
	and.w	#$03e0,d0
	or.w	d0,d1
	move.w	8(sp),d0
	lsr.w	#3,d0
	or.w	d0,d1
	moveq	#0,d0
	moveq	#4-1,d2			; red
.wr:	moveq	#4-1,d3			; green
.wg:	moveq	#4-1,d4			; blue
.wb:	move.b	(a1),d0
	addq.l	#4,a1
	move.w	d0,(a5,d1.w*2)
	addq.w	#1,d1
	dbf	d4,.wb
	add.w	#32-4,d1
	dbf	d3,.wg
	add.w	#1024-4*32,d1
	dbf	d2,.wr
	move.w	10(sp),d1
	moveq	#0,d0
	move.w	(a5,d1.w*2),d0
	lea	44(sp),sp
	movem.l	(sp)+,d1-d7/a0-a3/a5-a6
	rts
; (the squares a1 of d1.w and the 3 points 8 on, into a2)
.four:	move.l	(a1,d1.w*4),(a2)+
	subq.w	#8,d1
	move.l	(a1,d1.w*4),(a2)+
	subq.w	#8,d1
	move.l	(a1,d1.w*4),(a2)+
	subq.w	#8,d1
	move.l	(a1,d1.w*4),(a2)+
	rts
CgxName:	dc.b	"cybergraphics.library",0
	even

;--------------------------------------------------------------------
; PalFree - release the cube's pens
;--------------------------------------------------------------------
PalFree:
	tst.l	g_PalReady(a4)
	beq.s	.x
	clr.l	g_PalReady(a4)
	move.l	g_CgxBase(a4),d0
	beq.s	.nc
	clr.l	g_CgxBase(a4)
	move.l	d0,a1
	EXEC	CloseLibrary
.nc:
	movem.l	d2/a2,-(sp)
	lea	g_Cube(a4),a2
	move.l	g_PalCount(a4),d2
	bsr.s	.rel
	lea	g_PalExtra(a4),a2
	move.l	g_PalXCount(a4),d2
	clr.l	g_PalXCount(a4)
	bsr.s	.rel
	clr.l	g_PalN(a4)
	move.l	g_PalMap(a4),a1		; the screen's colours' block
	lea	g_CubeW(a4),a0
	move.l	a0,g_PalMap(a4)
	cmp.l	a0,a1
	beq.s	.nb
	EXEC	FreeVec
.nb:	movem.l	(sp)+,d2/a2
.x:	rts
; (d2 pens at a2)
.rel:	bra.s	.e
.l:	move.l	g_ColorMap(a4),a0
	moveq	#0,d0
	move.b	(a2)+,d0
	GFX	ReleasePen
.e:	dbf	d2,.l
	rts

;--------------------------------------------------------------------
; PicToBitMap - the decoded image as a bitmap like the screen's
; In:  d0 = width, d1 = height wanted
; Out: d0 = bitmap or 0; g_PbmMask = its mask plane (a set bit: drawn)
;      or 0 if all of it is drawn
;--------------------------------------------------------------------
PicToBitMap:
	movem.l	d2-d7/a2-a3/a5-a6,-(sp)
	clr.l	g_PbmMask(a4)
	clr.l	g_PbmXMap(a4)
	clr.l	g_PbmBuf(a4)
	clr.l	g_PbmSave(a4)
	move.l	d0,g_PbmW(a4)
	move.l	d1,g_PbmH(a4)
	move.l	g_PalDepth(a4),d2	; the bitmap
	moveq	#BMF_CLEAR,d3
	move.l	g_PalFriend(a4),a0
	GFX	AllocBitMap
	move.l	d0,d7			; d7 = bitmap
	beq	.x
	clr.l	g_PbmPlanar(a4)		; a standard planar one: c2p by hand
	tst.l	g_CgxBase(a4)
	bne.s	.np
	move.l	d7,a0
	moveq	#BMA_FLAGS,d1
	GFX	GetBitMapAttr
	and.l	#BMF_STANDARD,d0
	move.l	d0,g_PbmPlanar(a4)
.np:
	move.l	g_PbmW(a4),d0		; source x of each column, in bytes
	lsl.l	#2,d0
	jsr	PicAlloc
	move.l	d0,g_PbmXMap(a4)
	beq	.fail
	move.l	d0,a0
	moveq	#0,d2
.xm:	move.l	d2,d0
	mulu.l	g_PicW(a4),d0
	divu.l	g_PbmW(a4),d0
	lsl.l	#2,d0
	move.l	d0,(a0)+
	addq.l	#1,d2
	cmp.l	g_PbmW(a4),d2
	blo.s	.xm
	move.l	g_PbmW(a4),d0		; one row of pens (or of ARGB)
	addq.l	#1,d0
	lsl.l	#2,d0
	jsr	PicAlloc
	move.l	d0,g_PbmBuf(a4)
	beq	.fail
	clr.l	g_PbmSave(a4)		; the disk cache wants the pixels
	tst.l	g_PbmKeep(a4)
	beq.s	.nk
	move.l	g_PbmW(a4),d0
	mulu.l	g_PbmH(a4),d0
	tst.l	g_CgxBase(a4)
	beq.s	.k1
	lsl.l	#2,d0
.k1:	moveq	#MEMF_ANY,d1
	jsr	MemVec
	move.l	d0,g_PbmSave(a4)	; (none: not kept)
.nk:	move.l	g_PbmW(a4),d0		; the mask (freed if not needed)
	move.l	g_PbmH(a4),d1
	GFX	AllocRaster
	move.l	d0,g_PbmMask(a4)
	beq	.fail
	move.l	g_PbmW(a4),d0
	add.l	#15,d0
	lsr.l	#4,d0
	add.l	d0,d0
	move.l	d0,g_PbmMaskBPR(a4)
	mulu.l	g_PbmH(a4),d0
	move.l	g_PbmMask(a4),a0
	lsr.l	#1,d0
	moveq	#-1,d1		; all set: holes clear their bits
	bra.s	.mce
.mc:	move.w	d1,(a0)+
.mce:	subq.l	#1,d0
	bpl.s	.mc
	clr.l	g_PbmHoles(a4)
	lea	g_PbmRP(a4),a1		; a RastPort for WriteChunkyPixels
	GFX	InitRastPort
	move.l	d7,g_PbmRP+rp_BitMap(a4)
	move.l	g_PalMap(a4),a3		; a3 = the pens (by index)
	moveq	#0,d3			; d3 = row
.row:	cmp.l	g_PbmH(a4),d3
	bhs	.done
	move.l	d3,d0			; the source row
	mulu.l	g_PicH(a4),d0
	divu.l	g_PbmH(a4),d0
	mulu.l	g_PicW(a4),d0
	move.l	g_PicData(a4),a1
	lea	(a1,d0.l*4),a1		; a1 = source row
	moveq	#3,d0			; a5 = the dither tables of this row
	and.l	d3,d0
	move.l	g_Dither(a4),d1		; (the plain row: with DITHERING=off,
	cmp.l	#DITHER_ALL,d1		; and for a background unless =all)
	beq.s	.dr
	cmp.l	#DITHER_OFF,d1
	beq.s	.pl
	tst.l	g_DecTile(a4)
	beq.s	.dr
.pl:	moveq	#4,d0
.dr:	lsl.l	#8,d0
	lsl.l	#3,d0
	lea	g_DitTab(a4),a5
	add.l	d0,a5
	move.l	g_PbmXMap(a4),a0
	move.l	g_PbmBuf(a4),a2
	move.l	d3,d0			; a6 = mask row
	mulu.l	g_PbmMaskBPR(a4),d0
	move.l	g_PbmMask(a4),a6
	add.l	d0,a6
	PROFB	0
	tst.l	g_CgxBase(a4)		; true colour: the pixels as they are
	bne	.true
	move.l	g_PbmW(a4),d2		; d2 = pixels left
	moveq	#0,d1			; (d1, d4: bytes, the rest stays 0)
	moveq	#0,d4
.p0:	move.l	(a0)+,d0
	move.l	(a1,d0.l),d0		; ARGB
	bpl.s	.h0			; less than half opaque
	move.b	d0,d1
	move.w	2*(2*DIT_CH+0*256)(a5,d1.w*2),d4	; blue
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*(DIT_CH+0*256)(a5,d1.w*2),d4	; green
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*0*256(a5,d1.w*2),d4		; red
	move.w	(a3,d4.w*2),d0
	bmi.s	.f0			; (not found yet)
	move.b	d0,(a2)+
.n0:	subq.l	#1,d2
	beq.s	.rowd
.p1:	move.l	(a0)+,d0
	move.l	(a1,d0.l),d0		; ARGB
	bpl.s	.h1			; less than half opaque
	move.b	d0,d1
	move.w	2*(2*DIT_CH+1*256)(a5,d1.w*2),d4	; blue
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*(DIT_CH+1*256)(a5,d1.w*2),d4	; green
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*1*256(a5,d1.w*2),d4		; red
	move.w	(a3,d4.w*2),d0
	bmi.s	.f1			; (not found yet)
	move.b	d0,(a2)+
.n1:	subq.l	#1,d2
	beq.s	.rowd
.p2:	move.l	(a0)+,d0
	move.l	(a1,d0.l),d0		; ARGB
	bpl.s	.h2			; less than half opaque
	move.b	d0,d1
	move.w	2*(2*DIT_CH+2*256)(a5,d1.w*2),d4	; blue
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*(DIT_CH+2*256)(a5,d1.w*2),d4	; green
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*2*256(a5,d1.w*2),d4		; red
	move.w	(a3,d4.w*2),d0
	bmi.s	.f2			; (not found yet)
	move.b	d0,(a2)+
.n2:	subq.l	#1,d2
	beq.s	.rowd
.p3:	move.l	(a0)+,d0
	move.l	(a1,d0.l),d0		; ARGB
	bpl.s	.h3			; less than half opaque
	move.b	d0,d1
	move.w	2*(2*DIT_CH+3*256)(a5,d1.w*2),d4	; blue
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*(DIT_CH+3*256)(a5,d1.w*2),d4	; green
	lsr.l	#8,d0
	move.b	d0,d1
	add.w	2*3*256(a5,d1.w*2),d4		; red
	move.w	(a3,d4.w*2),d0
	bmi.s	.f3			; (not found yet)
	move.b	d0,(a2)+
.n3:	subq.l	#1,d2
	beq.s	.rowd
	bra.s	.p0
.h0:	bsr	PbmHole
	bra.s	.n0
.h1:	bsr	PbmHole
	bra.s	.n1
.h2:	bsr	PbmHole
	bra.s	.n2
.h3:	bsr	PbmHole
	bra.s	.n3
.f0:	bsr	PalFill
	move.b	d0,(a2)+
	bra.s	.n0
.f1:	bsr	PalFill
	move.b	d0,(a2)+
	bra.s	.n1
.f2:	bsr	PalFill
	move.b	d0,(a2)+
	bra.s	.n2
.f3:	bsr	PalFill
	move.b	d0,(a2)+
	bra.s	.n3
.rowd:
	PROFE	0
	bsr	PbmKeepRow		; (kept for the disk cache)
	PROFB	1
	tst.l	g_PbmPlanar(a4)		; planes: Velox's own c2p
	beq.s	.wcp
	move.l	d3,d0
	move.l	d7,a0
	bsr	C2PRow
	bra.s	.wcd
.wcp:	lea	g_PbmRP(a4),a0		; the row into the bitmap
	moveq	#0,d0
	move.l	d3,d1
	move.l	g_PbmW(a4),d2
	subq.l	#1,d2
	move.l	g_PbmBuf(a4),a2
	move.l	d3,-(sp)
	move.l	g_PbmW(a4),d4
	GFX	WriteChunkyPixels
	move.l	(sp)+,d3
.wcd:	PROFE	1
	addq.l	#1,d3
	bra	.row
.true:	move.l	g_PbmW(a4),d2		; ARGB, and the mask
.tp:	move.l	(a0)+,d0
	move.l	(a1,d0.l),d0
	bmi.s	.tn
	bsr	PbmHole
	subq.l	#1,a2			; (the pixel itself after all)
.tn:	move.l	d0,(a2)+
	subq.l	#1,d2
	bne.s	.tp
	bsr	PbmKeepRow
	movem.l	d2-d7/a2-a3,-(sp)	; WritePixelArray(buf, 0, 0, mod,
	move.l	g_PbmBuf(a4),a0		; rp, 0, row, width, 1, ARGB)
	moveq	#0,d0
	moveq	#0,d1
	move.l	g_PbmW(a4),d2
	lsl.l	#2,d2
	lea	g_PbmRP(a4),a1
	move.l	d3,d4
	moveq	#0,d3
	move.l	g_PbmW(a4),d5
	moveq	#1,d6
	moveq	#RECTFMT_ARGB,d7
	move.l	g_CgxBase(a4),a6
	jsr	_LVOWritePixelArray(a6)
	movem.l	(sp)+,d2-d7/a2-a3
	addq.l	#1,d3
	bra	.row
.done:	tst.b	g_PbmHoles(a4)		; no holes: no mask
	bne.s	.free
	bsr	FreeMask
	bra.s	.free
.fail:	bsr	FreeMask
	bsr	PbmKeepFree
	GFX	WaitBlit
	move.l	d7,a0
	GFX	FreeBitMap
	moveq	#0,d7
.free:	move.l	g_PbmXMap(a4),a1
	jsr	PicFreeMem
	move.l	g_PbmBuf(a4),a1
	jsr	PicFreeMem
.x:	move.l	d7,d0
	movem.l	(sp)+,d2-d7/a2-a3/a5-a6
	rts

; PbmKeepRow - with g_PbmSave (the disk cache wants the image), copy
; row d3 of g_PbmBuf there: W pens, or W ARGB longs (d0-d1/a0-a1 kept)
PbmKeepRow:
	tst.l	g_PbmSave(a4)
	beq.s	.x
	movem.l	d0-d1/a0-a1,-(sp)
	move.l	g_PbmW(a4),d1
	tst.l	g_CgxBase(a4)
	beq.s	.b
	lsl.l	#2,d1
.b:	move.l	d3,d0
	mulu.l	d1,d0
	move.l	g_PbmSave(a4),a1
	add.l	d0,a1
	move.l	g_PbmBuf(a4),a0
	move.l	d1,d0
	lsr.l	#2,d0			; longs, then the last bytes
	bra.s	.le
.l:	move.l	(a0)+,(a1)+
.le:	subq.l	#1,d0
	bpl.s	.l
	and.w	#3,d1
	bra.s	.ce
.c:	move.b	(a0)+,(a1)+
.ce:	dbf	d1,.c
	movem.l	(sp)+,d0-d1/a0-a1
.x:	rts

; PbmKeepFree - free g_PbmSave
PbmKeepFree:
	move.l	g_PbmSave(a4),d0
	beq.s	.x
	clr.l	g_PbmSave(a4)
	move.l	d0,a1
	EXEC	FreeVec
.x:	rts

;--------------------------------------------------------------------
; PicFromCache - the bitmap of an image kept in the disk cache: d0 x d1
; pixels at a0 (pens, or ARGB longs on screens of 15 bits and more),
; mask a1 (the bytes of a raster) or 0
; Out: d0 = bitmap or 0, g_PbmMask = its mask (a raster) or 0
;--------------------------------------------------------------------
PicFromCache:
	movem.l	d2-d7/a2-a3/a5-a6,-(sp)
	move.l	a0,a3			; a3 = pixels, a5 = mask
	move.l	a1,a5
	move.l	d0,g_PbmW(a4)
	move.l	d1,g_PbmH(a4)
	clr.l	g_PbmMask(a4)
	move.l	g_PalDepth(a4),d2	; the bitmap
	moveq	#BMF_CLEAR,d3
	move.l	g_PalFriend(a4),a0
	GFX	AllocBitMap
	move.l	d0,d7
	beq	.x
	lea	g_PbmRP(a4),a1
	GFX	InitRastPort
	move.l	d7,g_PbmRP+rp_BitMap(a4)
	tst.l	g_CgxBase(a4)
	bne.s	.true
	clr.l	g_PbmPlanar(a4)		; planar: Velox's c2p, a row at a time
	move.l	d7,a0
	moveq	#BMA_FLAGS,d1
	GFX	GetBitMapAttr
	and.l	#BMF_STANDARD,d0
	beq.s	.wcp
	moveq	#0,d3
.row:	cmp.l	g_PbmH(a4),d3
	bhs.s	.mask
	move.l	d3,d0
	mulu.l	g_PbmW(a4),d0
	add.l	a3,d0
	move.l	d0,g_PbmBuf(a4)
	move.l	d3,d0
	move.l	d7,a0
	bsr	C2PRow
	addq.l	#1,d3
	bra.s	.row
.wcp:	lea	g_PbmRP(a4),a0		; else all at once
	moveq	#0,d0
	moveq	#0,d1
	move.l	g_PbmW(a4),d2
	subq.l	#1,d2
	move.l	g_PbmH(a4),d3
	subq.l	#1,d3
	move.l	a3,a2
	move.l	g_PbmW(a4),d4
	GFX	WriteChunkyPixels
	bra.s	.mask
.true:	move.l	a3,a0			; WritePixelArray(pixels, 0, 0, mod,
	moveq	#0,d0			; rp, 0, 0, w, h, ARGB)
	moveq	#0,d1
	move.l	g_PbmW(a4),d2
	lsl.l	#2,d2
	lea	g_PbmRP(a4),a1
	moveq	#0,d3
	moveq	#0,d4
	move.l	g_PbmW(a4),d5
	move.l	g_PbmH(a4),d6
	moveq	#RECTFMT_ARGB,d7	; (the bitmap: in the RastPort)
	move.l	g_CgxBase(a4),a6
	jsr	_LVOWritePixelArray(a6)
	move.l	g_PbmRP+rp_BitMap(a4),d7
.mask:	clr.l	g_PbmBuf(a4)
	move.l	a5,d0			; the mask: a raster of its own
	beq.s	.done
	move.l	g_PbmW(a4),d0
	move.l	g_PbmH(a4),d1
	GFX	AllocRaster
	move.l	d0,g_PbmMask(a4)
	beq.s	.done
	move.l	d0,a1
	move.l	g_PbmW(a4),d0
	add.l	#15,d0
	lsr.l	#4,d0
	add.l	d0,d0
	mulu.l	g_PbmH(a4),d0
	move.l	a5,a0
	bra.s	.me
.m:	move.b	(a0)+,(a1)+
.me:	subq.l	#1,d0
	bpl.s	.m
.done:	move.l	d7,d0
.x:	movem.l	(sp)+,d2-d7/a2-a3/a5-a6
	rts

; PbmHole - a hole (less than half opaque) at the pixel d2 from the end
; of the row (g_PbmW): clear its bit in the mask row a6, any pen to
; (a2)+ (not drawn); Out: d1 = 0 (d0, d2 kept)
PbmHole:
	move.b	(a3),(a2)+
	st	g_PbmHoles(a4)
	move.l	d0,-(sp)
	move.l	g_PbmW(a4),d0
	sub.l	d2,d0			; x
	move.l	d0,d1
	lsr.l	#3,d0
	not.b	d1			; bit 7 - x & 7
	bclr	d1,(a6,d0.l)
	movem.l	(sp)+,d0
	moveq	#0,d1
	rts

; C2PRow - the row of pens g_PbmBuf (g_PbmW of them) into row d0 of
; the planes of bitmap a0 (standard, planar): 8 pixels at a time,
; each pen's bits shifted in through the tables (g_C2pLo/Hi), then a
; byte to each plane.  8 pixels take no end checks, and 8 planes are
; written without a loop.
C2PRow:
	movem.l	d2-d7/a2-a3,-(sp)
	moveq	#0,d1
	move.w	bm_BytesPerRow(a0),d1
	mulu.l	d1,d0			; the row's offset in a plane
	lea	-32(sp),sp		; the planes' rows
	moveq	#0,d7
	move.b	bm_Depth(a0),d7		; d7 = depth
	cmp.l	#8,d7
	bls.s	.d
	moveq	#8,d7
.d:	lea	bm_Planes(a0),a1
	move.l	sp,a2
	move.l	d7,d1
	bra.s	.pe
.pl:	move.l	(a1)+,d2
	add.l	d0,d2
	move.l	d2,(a2)+
.pe:	dbf	d1,.pl
	move.l	g_PbmBuf(a4),a0		; a0 = pens
	lea	g_C2pLo(a4),a1		; a1 = tables
	move.l	g_PbmW(a4),d6		; d6 = pixels left
	moveq	#0,d5			; d5 = byte in the row
	moveq	#0,d4			; (d4: a byte, the rest stays 0)
.g:	moveq	#0,d0			; planes 0-3
	moveq	#0,d1			; planes 4-7
	moveq	#8-1,d3
	cmp.l	d3,d6
	bls.s	.part
	subq.l	#8,d6			; 8 pixels
.p8:	move.b	(a0)+,d4
	add.l	d0,d0
	or.l	(a1,d4.l*4),d0
	add.l	d1,d1
	or.l	1024(a1,d4.l*4),d1
	dbf	d3,.p8
.put:	cmp.w	#8,d7
	bne.s	.wl
	move.l	(sp),a3
	move.b	d0,(a3,d5.l)
	lsr.l	#8,d0
	move.l	4(sp),a3
	move.b	d0,(a3,d5.l)
	lsr.l	#8,d0
	move.l	8(sp),a3
	move.b	d0,(a3,d5.l)
	lsr.l	#8,d0
	move.l	12(sp),a3
	move.b	d0,(a3,d5.l)
	move.l	16(sp),a3
	move.b	d1,(a3,d5.l)
	lsr.l	#8,d1
	move.l	20(sp),a3
	move.b	d1,(a3,d5.l)
	lsr.l	#8,d1
	move.l	24(sp),a3
	move.b	d1,(a3,d5.l)
	lsr.l	#8,d1
	move.l	28(sp),a3
	move.b	d1,(a3,d5.l)
.wd:	addq.l	#1,d5
	tst.l	d6
	bne.s	.g
	lea	32(sp),sp
	movem.l	(sp)+,d2-d7/a2-a3
	rts
.part:					; the last pixels (past the end: pen 0)
.px:	moveq	#0,d4
	tst.l	d6
	beq.s	.z
	move.b	(a0)+,d4
	subq.l	#1,d6
.z:	add.l	d0,d0
	or.l	(a1,d4.l*4),d0
	add.l	d1,d1
	or.l	1024(a1,d4.l*4),d1
	dbf	d3,.px
	bra.s	.put
.wl:	move.l	sp,a2			; fewer planes: a byte to each
	move.l	d7,d3
	subq.l	#1,d3
	moveq	#4,d2
.w:	move.l	(a2)+,a3
	move.b	d0,(a3,d5.l)
	lsr.l	#8,d0
	subq.l	#1,d2
	bne.s	.wn
	move.l	d1,d0			; then planes 4-7
.wn:	dbf	d3,.w
	bra.s	.wd

; FreeMask - free g_PbmMask (if any)
FreeMask:
	move.l	g_PbmMask(a4),d0
	beq.s	.x
	clr.l	g_PbmMask(a4)
	move.l	d0,a0
	move.l	g_PbmW(a4),d0
	move.l	g_PbmH(a4),d1
	GFX	FreeRaster
.x:	rts
