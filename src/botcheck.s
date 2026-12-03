;
; botcheck.s - bot checks that ask for a proof of work
;
; Anubis (https://github.com/TecharoHQ/anubis) answers a browser (a
; User-Agent with "Mozilla") with a page whose script finds a nonce for
; which SHA-256(randomData + nonce in decimal) begins with `difficulty`
; zero hex digits, then goes to .../api/pass-challenge, which sets the
; cookie that lets it in.  Its "sha256" method hashes the data's bytes
; (hex-decoded) and the nonce as 4 bytes, the difficulty in zero bits.
; Up to v1.15 the page holds only Anubis's version: its script asks for
; the challenge with a POST to .../api/make-challenge.
; Some sites have a check of their own like it
; (99musik.se): a script with const cfg = {"challenge":"...",
; "difficulty":N,"cookie":"name=%s; ..."} that hashes
; cfg.challenge + '.' + n the same way, sets the cookie (%s: what it
; hashed) and reloads the page.  Velox does that work itself:
; PageFixups notes the challenge (BotNote), the loader solves it once
; the page is shown (BotCheck) and goes on as a meta refresh would.
;

	include	"velox.i"

	xdef	BotNote,BotCheck,BotSolve,Sha256Init,Sha256Block,Sha256Final
	xref	DomGetAttr,StrIPrefix,StrIFind,StrCopy,SkipSpace,ParseDec
	xref	FmtUDec,TaskPoll,TaskNow,GuiStatus,LogEvent,UrlParse,CookieSet
	xref	StrCopyN,UrlResolve,HttpGet,BufFree,GuiNetHook

	section	code,code

;--------------------------------------------------------------------
; BotNote - (PageFixups) a <script>: is it a challenge (Anubis's, or a
; cfg one)?
; In: a0 = the element
;--------------------------------------------------------------------
BotNote:
	move.l	a0,-(sp)
	lea	AnId(pc),a1
	jsr	DomGetAttr
	tst.l	d0
	beq.s	.cfg
	move.l	d0,-(sp)
	move.l	d0,a0
	lea	IdChal(pc),a1
	jsr	StrIPrefix
	beq.s	.ver
	tst.b	(a0)
	bne.s	.ver
	addq.l	#4,sp
	bra.s	.yes
.ver:	move.l	(sp)+,a0		; Anubis's version alone: up to v1.15
	lea	IdVer(pc),a1		; the challenge is asked for (BotSolve)
	jsr	StrIPrefix
	beq.s	.cfg
	tst.b	(a0)
	bne.s	.cfg
	tst.l	g_BotNode(a4)		; (a challenge noted: that)
	beq.s	.yes
	bra.s	.x
.cfg:	move.l	(sp),a0			; a script of the page's own
	bsr	ScriptText
	beq.s	.x
	move.l	d0,a0
	move.l	d1,d0
	lea	MkCfg(pc),a1
	bsr	JFind
	beq.s	.x
.yes:	move.l	(sp),g_BotNode(a4)
.x:	addq.l	#4,sp
	rts

;--------------------------------------------------------------------
; BotCheck - (loader, the page shown) a challenge on it: solved, and
; the pass-challenge URL is then the meta refresh due now.  Not when
; the last page of the tab was a challenge solved too (its answer was
; not taken: no loop).
;--------------------------------------------------------------------
BotCheck:
	move.l	g_BotNode(a4),d0
	bne.s	.chal
	clr.l	g_BotRun(a4)		; an ordinary page
	rts
.chal:	clr.l	g_BotNode(a4)
	tst.l	g_TkAbort(a4)		; (stopped while it was shown)
	bne.s	.x
	tst.l	g_BotRun(a4)
	bne.s	.again
	move.l	d0,a0
	bsr	BotSolve
	beq.s	.x
	moveq	#1,d0
	move.l	d0,g_BotRun(a4)
	move.l	d0,g_RefreshTicks(a4)
.x:	rts
.again:	clr.l	g_BotRun(a4)		; (Reload tries again)
	lea	MsgFailed(pc),a0
	jmp	GuiStatus

;--------------------------------------------------------------------
; BotSolve - solve the challenge: the nonce, then the URL to go to
; (relative to g_PageUrl) in g_RefreshUrl (a cfg challenge: its cookie
; set, and the page itself).  Gives the window a turn now and then
; (TaskPoll); the status line counts the hashes.
; In:  a0 = the challenge's <script> element (BotNote; Anubis up to
;      v1.15: its version's, and the challenge is asked for)
; Out: d0 = 1 if solved, 0 if not (an unknown kind, or stopped)
;--------------------------------------------------------------------
	RSRESET
bs_Node		rs.l	1		; the challenge's <script>
bs_T0		rs.l	1		; when the work began (ticks)
bs_Mid		rs.l	8		; the hash after the data's full blocks
bs_Work		rs.l	8		; the hash of a try
bs_Tail		rs.b	128		; the rest of the data, the separator,
					; the nonce, then the padding: the
					; last block or two
bs_Id		rs.b	68		; Anubis: the challenge's id
bs_Sep		rs.b	8		; cfg: between the data and the nonce,
bs_Chal		rs.b	164		; the data,
bs_Tpl		rs.b	192		; the cookie (%s: data, separator, nonce)
bs_Got		rs.w	1		; 1: the challenge was asked for
bs_Bin		rs.w	1		; Anubis's "sha256": the data hex-decoded
					; (in bs_Chal), the nonce 4 bytes: 1 big-,
					; 2 little-endian (0: text, decimal)
BS_SIZE		rs.b	0

BotSolve:
	movem.l	d2-d7/a2-a3/a5,-(sp)
	lea	-BS_SIZE(sp),sp
	move.l	sp,a5			; a5 = the frame
	move.l	a0,bs_Node(a5)
	clr.b	bs_Sep(a5)
	clr.b	bs_Tpl(a5)
	clr.w	bs_Bin(a5)
	clr.w	bs_Got(a5)
	lea	AnId(pc),a1		; Anubis up to v1.15: the challenge is
	jsr	DomGetAttr		; asked for
	tst.l	d0
	beq.s	.text
	move.l	d0,a0
	lea	IdVer(pc),a1
	jsr	StrIPrefix
	beq.s	.text
	tst.b	(a0)
	bne.s	.text
	bsr	.ask
	beq	.fail
	bra.s	.json
.text:	move.l	bs_Node(a5),a0
	bsr	ScriptText
	beq	.fail
	move.l	d0,a2			; a2 = the JSON
	lea	(a2,d1.l),a3		; a3 = its end
.json:
	lea	MkCfg(pc),a1		; a cfg challenge?
	bsr	.find
	bne	.cfg
	lea	JAlgo(pc),a1		; SHA-256: "fast" or "slow" (the data
	bsr	.find			; as text, the nonce in decimal), or
	beq	.fail			; "sha256" (bytes: bs_Bin)
	move.l	d0,a0
	move.l	(a0),d0
	cmp.l	#'fast',d0
	beq.s	.alg
	cmp.l	#'slow',d0
	beq.s	.alg
	cmp.l	#'sha2',d0
	bne	.fail
	cmp.w	#'56',4(a0)
	bne	.fail
	addq.l	#2,a0
	move.w	#1,bs_Bin(a5)
.alg:	cmp.b	#'"',4(a0)
	bne	.fail
	lea	JDiff(pc),a1		; zero hex digits wanted ("sha256":
	bsr	.find			; zero bits)
	beq	.fail
	move.l	d0,a0
	jsr	ParseDec
	tst.l	d1
	beq	.fail
	tst.w	bs_Bin(a5)
	bne.s	.bits
	cmp.l	#8,d0			; (8: 4 billion tries on average)
	bhi	.fail
	lsl.l	#2,d0
.bits:	cmp.l	#32,d0
	bhi	.fail
	bsr	DiffMask
	lea	JRandom(pc),a1		; the data (before v1.21: "challenge")
	bsr	.find
	bne.s	.dat
	lea	JChal(pc),a1
	bsr	.find
	beq	.fail
.dat:	move.l	d0,a0
	bsr	.slen
	beq	.fail
	move.l	a0,d6			; d6 = the data
	move.l	d0,d7			; d7 = its length
	clr.b	bs_Id(a5)		; its id (since v1.21)
	lea	JId(pc),a1
	bsr	.find
	beq.s	.noid
	move.l	d0,a0
	bsr	.slen
	cmp.l	#64,d0
	bhi	.fail
	lea	bs_Id(a5),a1
	bra.s	.ice
.ic:	move.b	(a0)+,(a1)+
.ice:	dbf	d0,.ic
	clr.b	(a1)
.noid:	tst.w	bs_Bin(a5)		; "sha256": the data's bytes
	beq.s	.hashp
	cmp.l	#160,d7
	bhi	.fail
	move.l	d6,a0
	lea	bs_Chal(a5),a1
	move.l	a1,d6
	lsr.l	#1,d7
	beq	.fail
	move.l	d7,d1
	bra.s	.hde
.hd:	move.b	(a0)+,d0
	bsr	HexNib
	bmi	.fail
	lsl.b	#4,d0
	move.b	d0,(a1)
	move.b	(a0)+,d0
	bsr	HexNib
	bmi	.fail
	or.b	d0,(a1)+
.hde:	dbf	d1,.hd
	tst.b	-1(a1)			; the last byte from $80: little-endian
	bpl.s	.hashp
	move.w	#2,bs_Bin(a5)
.hashp:	lea	bs_Mid(a5),a0		; the data's full blocks: once
	bsr	Sha256Init
	move.l	d6,a2
	moveq	#63,d4
	and.l	d7,d4			; d4 = the bytes after them
	move.l	d7,d5
	sub.l	d4,d5			; d5 = the bytes in them
	move.l	d5,d2
.blk:	tst.l	d2
	beq.s	.rest
	lea	bs_Mid(a5),a0
	move.l	a2,a1
	bsr	Sha256Block
	lea	64(a2),a2
	moveq	#64,d0
	sub.l	d0,d2
	bra.s	.blk
.rest:	lea	bs_Tail(a5),a1
	move.l	d4,d0
	bra.s	.rce
.rc:	move.b	(a2)+,(a1)+
.rce:	dbf	d0,.rc
	lea	bs_Sep(a5),a0		; then the separator
.sep:	move.b	(a0)+,(a1)+
	bne.s	.sep
	subq.l	#1,a1
	move.l	a1,d4
	lea	bs_Tail(a5),a0
	sub.l	a0,d4			; d4 = where the nonce goes
	jsr	TaskNow
	move.l	d0,bs_T0(a5)
	moveq	#0,d2			; d2 = the nonce
	moveq	#-1,d7			; d7 = the length padded for
	bsr	.status
.try:	lea	bs_Tail(a5,d4.l),a0	; a0 = the nonce
	move.w	bs_Bin(a5),d1
	bne.s	.nb
	lea	bs_Tail(a5,d6.l),a1	; in decimal: "0", then the last
	tst.l	d2			; one + 1, in place
	bne.s	.inc
	move.b	#'0',(a0)+
	bra.s	.nt
.inc:	move.l	a1,a6
.id:	addq.b	#1,-(a6)
	cmp.b	#'9',(a6)
	bls.s	.ie
	move.b	#'0',(a6)
	cmp.l	a0,a6
	bne.s	.id
	move.b	#'1',(a6)		; (9..9 + 1: a digit more)
	move.b	#'0',(a1)+
.ie:	move.l	a1,a0
	bra.s	.nt
.nb:	move.l	d2,d0
	subq.w	#1,d1			; 4 bytes, big- or little-endian
	beq.s	.nbe
	ror.w	#8,d0
	swap	d0
	ror.w	#8,d0
.nbe:	move.l	d0,(a0)+
.nt:	move.b	#$80,(a0)		; the padding
	move.l	a0,d6
	lea	bs_Tail(a5),a1
	sub.l	a1,d6			; d6 = the bytes to hash now
	cmp.l	d7,d6
	beq.s	.pdd
	move.l	d6,d7			; a new length: zeros after it, then
	lea	1(a0),a1		; the length in bits at the end of
	lea	bs_Tail+128(a5),a6	; the block (or of a second one)
.pz:	clr.b	(a1)+
	cmp.l	a6,a1
	blo.s	.pz
	lea	bs_Tail+56(a5),a1
	moveq	#56,d0
	cmp.l	d0,d6
	blo.s	.pl
	lea	64(a1),a1
.pl:	move.l	d5,d0
	add.l	d6,d0
	rol.l	#3,d0
	moveq	#7,d1
	and.l	d0,d1
	move.l	d1,(a1)+
	eor.l	d1,d0
	move.l	d0,(a1)
.pdd:	lea	bs_Mid(a5),a0
	lea	bs_Work(a5),a1
	moveq	#7,d0
.cpw:	move.l	(a0)+,(a1)+
	dbf	d0,.cpw
	lea	bs_Work(a5),a0
	lea	bs_Tail(a5),a1
	bsr	Sha256Block
	moveq	#56,d0
	cmp.l	d0,d6
	blo.s	.h1
	lea	bs_Work(a5),a0
	lea	bs_Tail+64(a5),a1
	bsr	Sha256Block
.h1:	move.l	bs_Work(a5),d0
	and.l	d3,d0
	beq.s	.found
	addq.l	#1,d2
	moveq	#63,d0
	and.l	d2,d0
	bne.s	.try
	jsr	TaskPoll		; (stopped: the page stays)
	bne	.fail
	move.l	d2,d0
	and.w	#1023,d0
	bne.s	.try
	bsr	.status
	bra.s	.try

	; the URL: [prefix]/.within.website/x/cmd/anubis/api/pass-challenge
	; ?id=ID&response=HASH&nonce=N&redir=URL&elapsedTime=MS
.found:	lea	LogBot(pc),a0		; (for tests)
	suba.l	a1,a1
	move.l	d2,d0
	jsr	LogEvent
	lea	g_RefreshUrl(a4),a2	; a2 = where it goes on
	lea	g_RefreshUrl+URL_MAX-1(a4),a3	; a3 = the end
	tst.b	bs_Tpl(a5)
	bne	.cookie
	lea	IdBase(pc),a1		; Anubis below a path
	bsr	.sib
	beq.s	.nob
	move.l	d0,a0
	bsr	.jval
	bsr	PutN
.nob:	lea	SPass(pc),a0
	bsr	PutS
	tst.b	bs_Id(a5)
	beq.s	.nid
	lea	SId(pc),a0
	bsr	PutS
	lea	bs_Id(a5),a0
	bsr	PutEnc
	moveq	#'&',d0
	bsr	PutC
.nid:	lea	SResp(pc),a0
	bsr	PutS
	moveq	#0,d6
.hx:	move.b	bs_Work(a5,d6.l),d0
	bsr	PutHex
	addq.l	#1,d6
	cmp.w	#32,d6
	blo.s	.hx
	lea	SNonce(pc),a0
	bsr	PutS
	move.l	d2,d0
	bsr	PutD
	lea	SRedir(pc),a0
	bsr	PutS
	lea	IdPublic(pc),a1		; Anubis on a host of its own: the
	bsr	.sib			; page's redir parameter
	beq.s	.href
	move.l	d0,a0
	bsr	.jval
	beq.s	.href
	lea	g_PageUrl(a4),a1
	subq.l	#1,d0
.pub:	cmpm.b	(a0)+,(a1)+
	dbne	d0,.pub
	bne.s	.href
	lea	g_PageUrl(a4),a0
	lea	SQRedir(pc),a1
	jsr	StrIFind
	bne.s	.rcp
	lea	g_PageUrl(a4),a0
	lea	SARedir(pc),a1
	jsr	StrIFind
	bne.s	.rcp
	lea	SSlash(pc),a0		; (none: the site's root)
	bsr	PutEnc
	bra.s	.el
.rcp:	move.b	(a0)+,d0		; (encoded already)
	beq.s	.el
	cmp.b	#'&',d0
	beq.s	.el
	cmp.b	#'#',d0
	beq.s	.el
	bsr	PutC
	bra.s	.rcp
.href:	lea	g_PageUrl(a4),a0
	bsr	PutEnc
.el:	lea	SElapsed(pc),a0
	bsr	PutS
	jsr	TaskNow			; (ticks: 20 ms)
	sub.l	bs_T0(a5),d0
	bpl.s	.ms
	moveq	#0,d0			; (past midnight)
.ms:	mulu.l	#20,d0
	bsr	PutD
	cmp.l	a3,a2			; (full: cut short)
	bhs.s	.fail
	clr.b	(a2)
	moveq	#1,d0
	bra.s	.x
.fail:	moveq	#0,d0
.x:	tst.w	bs_Got(a5)		; (the challenge asked for: its text)
	beq.s	.x2
	movem.l	d0,-(sp)
	lea	g_Resp+r_Body(a4),a0
	jsr	BufFree
	movem.l	(sp)+,d0
.x2:	lea	BS_SIZE(sp),sp
	movem.l	(sp)+,d2-d7/a2-a3/a5
	tst.l	d0
	rts

; .ask - (Anubis up to v1.15: its version alone in the page) the
; challenge from a POST to .../api/make-challenge
; Out: d0 = 1 if it came (a2 .. a3: its JSON, in g_Resp's body), CCR set
.ask:	move.l	bs_Node(a5),a0		; "v1.N", N up to 15
	bsr	ScriptText
	beq.s	.an
	move.l	d0,a0
	jsr	SkipSpace
	cmp.b	#'"',(a0)+
	bne.s	.an
	cmp.b	#'v',(a0)
	bne.s	.av
	addq.l	#1,a0
.av:	jsr	ParseDec
	cmp.l	#1,d0
	bne.s	.an
	cmp.b	#'.',(a0)+
	bne.s	.an
	jsr	ParseDec
	tst.l	d1
	beq.s	.an
	cmp.l	#15,d0
	bhi.s	.an
	lea	g_PageUrl(a4),a0
	lea	SMake(pc),a1
	lea	g_UrlTmp2(a4),a2
	jsr	UrlResolve
	beq.s	.an
	lea	SEmpty(pc),a0		; a POST, with nothing in it
	move.l	a0,g_PostData(a4)
	clr.l	g_PostLen(a4)
	clr.l	g_PostMulti(a4)
	move.l	g_NetSigHook(a4),-(sp)	; (the window served meanwhile, as
	lea	GuiNetHook,a0		;  while the page came)
	move.l	a0,g_NetSigHook(a4)
	lea	g_UrlTmp2(a4),a0
	jsr	HttpGet
	move.l	(sp)+,g_NetSigHook(a4)
	move.w	#1,bs_Got(a5)
	cmp.l	#200,d0
	bne.s	.an
	move.l	g_Resp+r_Body+buf_Data(a4),a2
	move.l	g_Resp+r_Body+buf_Len(a4),d1
	lea	(a2,d1.l),a3
	moveq	#1,d0
	rts
.an:	moveq	#0,d0
	rts

	; a cfg challenge: the data, the separator (cfg.challenge + 'SEP'),
	; the cookie (JSON: \/ is /), SHA-256, the difficulty
.cfg:	move.l	d0,a0			; the separator, up to its '
	lea	bs_Sep(a5),a1
	moveq	#6,d1
.cs:	move.b	(a0)+,d0
	cmp.b	#39,d0
	beq.s	.cse
	move.b	d0,(a1)+
	dbf	d1,.cs
	bra	.fail
.cse:	clr.b	(a1)
	lea	JChal(pc),a1		; the data
	bsr	.find
	beq	.fail
	move.l	d0,a0
	bsr	.slen
	beq	.fail
	cmp.l	#160,d0
	bhi	.fail
	move.l	a0,d6
	move.l	d0,d7
	lea	bs_Chal(a5),a1
	bra.s	.cce
.cc:	move.b	(a0)+,(a1)+
.cce:	dbf	d0,.cc
	clr.b	(a1)
	lea	JCookie(pc),a1		; the cookie
	bsr	.find
	beq	.fail
	move.l	d0,a0
	bsr	.slen
	beq	.fail
	cmp.l	#190,d0
	bhi	.fail
	lea	bs_Tpl(a5),a1
	bra.s	.cke
.ck:	move.b	(a0)+,d1
	cmp.b	#92,d1			; (\x: x)
	bne.s	.ck1
	subq.l	#1,d0
	bmi.s	.ckx
	move.b	(a0)+,d1
.ck1:	move.b	d1,(a1)+
.cke:	dbf	d0,.ck
.ckx:	clr.b	(a1)
	lea	SSha(pc),a1
	bsr	.find
	beq	.fail
	lea	JDiff(pc),a1
	bsr	.find
	beq	.fail
	move.l	d0,a0
	jsr	ParseDec
	tst.l	d1
	beq	.fail
	cmp.l	#8,d0
	bhi	.fail
	lsl.l	#2,d0
	bsr	DiffMask
	bra	.noid

	; its answer: the cookie, set for the page; then the page again
.cookie:
	lea	bs_Tpl(a5),a0
.ct:	move.b	(a0)+,d0
	beq.s	.cte
	cmp.b	#'%',d0
	bne.s	.ctc
	cmp.b	#'s',(a0)
	bne.s	.ctc
	addq.l	#1,a0
	move.l	a0,-(sp)
	lea	bs_Chal(a5),a0
	bsr	PutS
	lea	bs_Sep(a5),a0
	bsr	PutS
	move.l	d2,d0
	bsr	PutD
	move.l	(sp)+,a0
	bra.s	.ct
.ctc:	bsr	PutC
	bra.s	.ct
.cte:	cmp.l	a3,a2
	bhs	.fail
	clr.b	(a2)
	lea	g_PageUrl(a4),a0
	lea	g_Parts(a4),a1
	jsr	UrlParse
	beq	.fail
	lea	g_RefreshUrl(a4),a0
	jsr	CookieSet
	lea	g_PageUrl(a4),a0
	lea	g_RefreshUrl(a4),a1
	move.l	#URL_MAX-1,d0
	jsr	StrCopyN
	moveq	#1,d0
	bra	.x

; .find - the value after "key": (needle a1) in the JSON a2 .. a3
; Out: d0 = where it begins, or 0
.find:	move.l	a2,a0
	move.l	a3,d0
	sub.l	a2,d0
	bra	JFind

; .slen - the length of the string a0 (after its '"') up to its '"'
; Out: d0 = length, 0 if there is no end before a3
.slen:	move.l	a0,a1
.sl:	cmp.l	a3,a1
	bhs.s	.sn
	cmp.b	#'"',(a1)+
	bne.s	.sl
	move.l	a1,d0
	sub.l	a0,d0
	subq.l	#1,d0
	rts
.sn:	moveq	#0,d0
	rts

; .status - "Bot check: N hashes"
.status:
	lea	g_StatusBuf(a4),a1
	lea	MsgCheck(pc),a0
	jsr	StrCopy
	move.l	a1,a0
	move.l	d2,d0
	jsr	FmtUDec
	move.l	a0,a1
	lea	MsgHashes(pc),a0
	jsr	StrCopy
	lea	g_StatusBuf(a4),a0
	jmp	GuiStatus

; .sib - the text of the <script> next to the challenge with id a1
; Out: d0 = the text or 0, d1 = its length
.sib:	move.l	a1,d7			; d7 = the id
	move.l	bs_Node(a5),a0
	move.l	n_Parent(a0),d0
	beq.s	.sbx
	move.l	d0,a0
	move.l	n_First(a0),d6		; d6 = each node
.sbl:	beq.s	.sbx
	move.l	d6,a0
	cmp.b	#DN_ELEMENT,n_Type(a0)
	bne.s	.sbn
	cmp.w	#TAG_SCRIPT,n_Tag(a0)
	bne.s	.sbn
	lea	AnId(pc),a1
	jsr	DomGetAttr
	tst.l	d0
	beq.s	.sbn
	move.l	d0,a0
	move.l	d7,a1
	jsr	StrIPrefix
	beq.s	.sbn
	tst.b	(a0)
	bne.s	.sbn
	move.l	d6,a0
	bra	ScriptText
.sbn:	move.l	d6,a0
	move.l	n_Next(a0),d6
	bra.s	.sbl
.sbx:	moveq	#0,d0
	rts

; .jval - the JSON string at a0 (after blanks)
; Out: a0 = its text, d0 = its length (0: none, or empty)
.jval:	jsr	SkipSpace
	cmp.b	#'"',(a0)+
	bne.s	.jv0
	moveq	#0,d0
.jvl:	cmp.b	#'"',(a0,d0.l)
	beq.s	.jvx
	addq.l	#1,d0
	cmp.w	#256,d0
	blo.s	.jvl
.jv0:	moveq	#0,d0
.jvx:	tst.l	d0
	rts

HexL:		dc.b	"0123456789abcdef"
AnId:		dc.b	"id",0
IdChal:		dc.b	"anubis_challenge",0
IdVer:		dc.b	"anubis_version",0
SMake:		dc.b	"/.within.website/x/cmd/anubis/api/make-challenge",0
SEmpty:		dc.b	0
IdBase:		dc.b	"anubis_base_prefix",0
IdPublic:	dc.b	"anubis_public_url",0
JAlgo:		dc.b	'"algorithm":"',0
JDiff:		dc.b	'"difficulty":',0
JRandom:	dc.b	'"randomData":"',0
JChal:		dc.b	'"challenge":"',0
JId:		dc.b	'"id":"',0
JCookie:	dc.b	'"cookie":"',0
MkCfg:		dc.b	"cfg.challenge + '",0
SSha:		dc.b	"'SHA-256'",0
SPass:		dc.b	"/.within.website/x/cmd/anubis/api/pass-challenge?",0
SId:		dc.b	"id=",0
SResp:		dc.b	"response=",0
SNonce:		dc.b	"&nonce=",0
SRedir:		dc.b	"&redir=",0
SElapsed:	dc.b	"&elapsedTime=",0
SQRedir:	dc.b	"?redir=",0
SARedir:	dc.b	"&redir=",0
SSlash:		dc.b	"/",0
MsgCheck:	dc.b	"Bot check: ",0
MsgHashes:	dc.b	" hashes",0
MsgFailed:	dc.b	"Bot check: the answer was not taken",0
LogBot:		dc.b	"botcheck",0
	even

;--------------------------------------------------------------------
; DiffMask - (BotSolve) d3 = the bits of a hash's first long that must
; be 0 for d0 zero bits (32 at most)
;--------------------------------------------------------------------
DiffMask:
	moveq	#0,d3
	tst.l	d0
	beq.s	.x
	moveq	#32,d1
	sub.l	d0,d1
	moveq	#-1,d3
	lsl.l	d1,d3
.x:	rts

;--------------------------------------------------------------------
; HexNib - a hex digit's value (d1, a1 kept)
; In: d0.b = the digit; Out: d0 = 0-15, or -1 if it is none (CCR set)
;--------------------------------------------------------------------
HexNib:
	cmp.b	#'0',d0
	blo.s	.no
	cmp.b	#'9',d0
	bls.s	.dig
	or.b	#$20,d0			; (A-F as a-f)
	cmp.b	#'a',d0
	blo.s	.no
	cmp.b	#'f',d0
	bhi.s	.no
	sub.b	#'a'-10,d0
	bra.s	.y
.dig:	sub.b	#'0',d0
.y:	and.l	#15,d0
	rts
.no:	moveq	#-1,d0
	rts

;--------------------------------------------------------------------
; Building BotSolve's URL: a2 = where it goes on, a3 = its end (kept
; there: nothing is written beyond it)
;--------------------------------------------------------------------

; PutN - append d0 bytes from a0
PutN:	bra.s	.pne
.pn:	cmp.l	a3,a2
	bhs.s	.pnx
	move.b	(a0)+,(a2)+
.pne:	dbf	d0,.pn
.pnx:	rts

; PutS - append string a0
PutS:	move.b	(a0)+,d0
	beq.s	.psx
	cmp.l	a3,a2
	bhs.s	.psx
	move.b	d0,(a2)+
	bra.s	PutS
.psx:	rts

; PutD - append d0 in decimal
PutD:	lea	-12(sp),sp
	move.l	sp,a0
	jsr	FmtUDec
	move.l	sp,a0
	bsr.s	PutS
	lea	12(sp),sp
	rts

; PutEnc - append string a0 URL-encoded, as a query value (d6/d7 used)
PutEnc:	move.l	a0,d7			; d7 = the string,
	moveq	#0,d6			; d6 = where in it
.en:	move.l	d7,a0
	move.b	(a0,d6.l),d0
	beq.s	.x
	addq.l	#1,d6
	move.b	d0,d1
	sub.b	#'0',d1
	cmp.b	#9,d1
	bls.s	.lit
	move.b	d0,d1
	or.b	#$20,d1
	sub.b	#'a',d1
	cmp.b	#25,d1
	bls.s	.lit
	cmp.b	#'-',d0
	beq.s	.lit
	cmp.b	#'.',d0
	beq.s	.lit
	cmp.b	#'_',d0
	beq.s	.lit
	moveq	#'%',d0
	bsr.s	PutC
	move.l	d7,a0
	move.b	-1(a0,d6.l),d0
	bsr.s	PutHex
	bra.s	.en
.lit:	bsr.s	PutC
	bra.s	.en
.x:	rts

; PutHex - append byte d0 as two hex digits
PutHex:	move.b	d0,-(sp)
	lsr.b	#4,d0
	bsr.s	PutHexD
	move.b	(sp)+,d0
PutHexD:
	and.w	#15,d0
	move.b	HexL(pc,d0.w),d0
; PutC - append d0
PutC:	cmp.l	a3,a2
	bhs.s	.pcx
	move.b	d0,(a2)+
.pcx:	rts

;--------------------------------------------------------------------
; ScriptText - the text of a <script>
; In:  a0 = the element
; Out: d0 = the text or 0, d1 = its length
;--------------------------------------------------------------------
ScriptText:
	move.l	n_First(a0),d0
	beq.s	.x
	move.l	d0,a0
	cmp.b	#DN_TEXT,n_Type(a0)
	bne.s	.no
	move.l	n_Data2(a0),d1
	move.l	n_Data(a0),d0
	rts
.no:	moveq	#0,d0
.x:	rts

;--------------------------------------------------------------------
; JFind - find a string in text that is not NUL terminated
; In:  a0 = text, d0 = its length, a1 = string (NUL terminated)
; Out: d0 = the end of its first match in the text, or 0
;--------------------------------------------------------------------
JFind:
	movem.l	d2/a2,-(sp)
	move.l	a0,a2			; a2 = where it is tried
	lea	(a0,d0.l),a0
	move.l	a0,d2			; d2 = the text's end
.p:	cmp.l	d2,a2
	bhs.s	.no
	move.l	a2,a0
	move.l	a1,a6
.c:	move.b	(a6)+,d0
	beq.s	.yes
	cmp.l	d2,a0
	bhs.s	.no
	cmp.b	(a0)+,d0
	beq.s	.c
	addq.l	#1,a2
	bra.s	.p
.yes:	move.l	a0,d0
	bra.s	.x
.no:	moveq	#0,d0
.x:	movem.l	(sp)+,d2/a2
	rts

;--------------------------------------------------------------------
; SHA-256 (FIPS 180-4).  A state is its 8 longs, the digest at the end.
;--------------------------------------------------------------------

; Sha256Init - In: a0 = the state, set to the initial hash
Sha256Init:
	lea	ShaIV(pc),a1
	moveq	#7,d0
.l:	move.l	(a1)+,(a0)+
	dbf	d0,.l
	rts

;--------------------------------------------------------------------
; Sha256Final - hash the last bytes of a message and pad it: the state
; is its digest then
; In: a0 = the state, a1 = the bytes, d0 = how many, d1 = the length
;     of the whole message (bytes)
;--------------------------------------------------------------------
Sha256Final:
	movem.l	d2-d3/a2-a3,-(sp)
	lea	-128(sp),sp
	move.l	a0,a2
	move.l	a1,a3
	move.l	d0,d2
	move.l	d1,d3
.full:	moveq	#64,d0			; whole blocks as they are
	cmp.l	d0,d2
	blo.s	.pad
	sub.l	d0,d2
	move.l	a2,a0
	move.l	a3,a1
	bsr.s	Sha256Block
	lea	64(a3),a3
	bra.s	.full
.pad:	move.l	sp,a0
	moveq	#31,d0
.clr:	clr.l	(a0)+
	dbf	d0,.clr
	move.l	sp,a0
	move.l	d2,d0
	bra.s	.cpe
.cp:	move.b	(a3)+,(a0)+
.cpe:	dbf	d0,.cp
	move.b	#$80,(a0)
	lea	56(sp),a0		; the length in bits, at the end of
	moveq	#56,d0			; the block (or of a second one)
	cmp.l	d0,d2
	blo.s	.len
	lea	64(a0),a0
.len:	move.l	d3,d0
	rol.l	#3,d0
	moveq	#7,d1
	and.l	d0,d1
	move.l	d1,(a0)+
	eor.l	d1,d0
	move.l	d0,(a0)
	move.l	a2,a0
	move.l	sp,a1
	bsr.s	Sha256Block
	moveq	#56,d0
	cmp.l	d0,d2
	blo.s	.x
	move.l	a2,a0
	lea	64(sp),a1
	bsr.s	Sha256Block
.x:	lea	128(sp),sp
	movem.l	(sp)+,d2-d3/a2-a3
	rts

;--------------------------------------------------------------------
; Sha256Block - hash one block of 64 bytes into the state.  The round
; loop fits in the 68020's instruction cache.
; In: a0 = the state, a1 = the block
;--------------------------------------------------------------------
Sha256Block:
	movem.l	d2-d7/a2-a3/a5,-(sp)
	lea	-256(sp),sp		; W[0..63]
	move.l	a0,-(sp)
	lea	4(sp),a0
	moveq	#15,d0
.ld:	move.l	(a1)+,(a0)+
	dbf	d0,.ld
	lea	4+256(sp),a1
.sch:	move.l	-8(a0),d2		; W[t-2]
	move.l	d2,d3
	lsr.l	#8,d3
	lsr.l	#2,d3
	swap	d2
	ror.l	#1,d2			; ror 17
	eor.l	d2,d3
	ror.l	#2,d2			; ror 19
	eor.l	d2,d3			; s1
	add.l	-28(a0),d3		; W[t-7]
	add.l	-64(a0),d3		; W[t-16]
	move.l	-60(a0),d2		; W[t-15]
	move.l	d2,d4
	lsr.l	#3,d4
	ror.l	#7,d2
	eor.l	d2,d4
	ror.l	#8,d2
	ror.l	#3,d2			; ror 18
	eor.l	d2,d4			; s0
	add.l	d4,d3
	move.l	d3,(a0)+
	cmp.l	a1,a0
	bne.s	.sch
	move.l	(sp),a0			; a b c in d0-d2, d in a2,
	movem.l	(a0),d0-d2/a2		; e f g in d3-d5, h in a3
	movem.l	16(a0),d3-d5/a3
	lea	4(sp),a0		; a0 = W[t]
	lea	ShaK(pc),a1		; a1 = K[t]
	lea	256(a1),a5
.rnd:	move.l	d3,d6			; T1 = h + S1(e) + Ch(e,f,g) + K + W
	ror.l	#6,d6
	move.l	d6,d7
	ror.l	#5,d6			; ror 11
	eor.l	d6,d7
	swap	d6
	rol.l	#2,d6			; ror 25
	eor.l	d6,d7
	move.l	d4,d6
	eor.l	d5,d6
	and.l	d3,d6
	eor.l	d5,d6
	add.l	d6,d7
	add.l	a3,d7
	add.l	(a0)+,d7
	add.l	(a1)+,d7
	move.l	d5,a3			; h = g, g = f, f = e
	move.l	d4,d5
	move.l	d3,d4
	move.l	a2,d3			; e = d + T1
	add.l	d7,d3
	move.l	d2,a2			; d = c
	move.l	d0,d6			; + Maj(a,b,c)
	or.l	d1,d6
	and.l	d2,d6
	move.l	d0,d2
	and.l	d1,d2
	or.l	d2,d6
	add.l	d6,d7
	move.l	d0,d6			; + S0(a)
	ror.l	#2,d6
	move.l	d6,d2
	swap	d6			; ror 18
	ror.l	#4,d6			; ror 22
	eor.l	d6,d2
	rol.l	#8,d6
	rol.l	#1,d6			; ror 13
	eor.l	d6,d2
	add.l	d2,d7
	move.l	d1,d2			; c = b, b = a, a = T1 + T2
	move.l	d0,d1
	move.l	d7,d0
	cmp.l	a5,a1
	bne.s	.rnd
	move.l	(sp)+,a0
	add.l	d0,(a0)+
	add.l	d1,(a0)+
	add.l	d2,(a0)+
	move.l	a2,d0
	add.l	d0,(a0)+
	add.l	d3,(a0)+
	add.l	d4,(a0)+
	add.l	d5,(a0)+
	move.l	a3,d0
	add.l	d0,(a0)
	lea	256(sp),sp
	movem.l	(sp)+,d2-d7/a2-a3/a5
	rts

ShaIV:	dc.l	$6a09e667,$bb67ae85,$3c6ef372,$a54ff53a
	dc.l	$510e527f,$9b05688c,$1f83d9ab,$5be0cd19
ShaK:	dc.l	$428a2f98,$71374491,$b5c0fbcf,$e9b5dba5
	dc.l	$3956c25b,$59f111f1,$923f82a4,$ab1c5ed5
	dc.l	$d807aa98,$12835b01,$243185be,$550c7dc3
	dc.l	$72be5d74,$80deb1fe,$9bdc06a7,$c19bf174
	dc.l	$e49b69c1,$efbe4786,$0fc19dc6,$240ca1cc
	dc.l	$2de92c6f,$4a7484aa,$5cb0a9dc,$76f988da
	dc.l	$983e5152,$a831c66d,$b00327c8,$bf597fc7
	dc.l	$c6e00bf3,$d5a79147,$06ca6351,$14292967
	dc.l	$27b70a85,$2e1b2138,$4d2c6dfc,$53380d13
	dc.l	$650a7354,$766a0abb,$81c2c92e,$92722c85
	dc.l	$a2bfe8a1,$a81a664b,$c24b8b70,$c76c51a3
	dc.l	$d192e819,$d6990624,$f40e3585,$106aa070
	dc.l	$19a4c116,$1e376c08,$2748774c,$34b0bcb5
	dc.l	$391c0cb3,$4ed8aa4a,$5b9cca4f,$682e6ff3
	dc.l	$748f82ee,$78a5636f,$84c87814,$8cc70208
	dc.l	$90befffa,$a4506ceb,$bef9a3f7,$c67178f2
