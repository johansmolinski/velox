;
; vecto.i - the interface of vecto.library, the FTP engine shared by
;            Vecto (the FTP client) and Velox (ftp:// pages)
;
; Copy this file into a program that uses the library; it needs nothing
; but the NDK's exec/types.i.
;
; Calling conventions (as any Amiga library): a6 = the library base,
; d0-d1/a0-a1 are scratch, everything else is kept.  Results come back
; in d0; failure is 0 (vxs_Error says why).
;
; Hooks (vxs_WaitHook, vxs_SigHook, vxs_ProgressHook, vxs_ReplyHook and the
; hooks given to VxList, VxRetr, VxStor) are plain routines called with
; a0 = the session.  They may change d0-d1/a0-a1/a6 and must keep the
; rest (a4 too: the library keeps the session there).  The library
; never calls them from another task.
;

	IFND	VECTO_I
VECTO_I	SET	1

VECTONAME	MACRO
	dc.b	"vecto.library",0
	ENDM
VECTO_VERSION	equ	0

;--------------------------------------------------------------------
; Functions
;--------------------------------------------------------------------
; VxNewSession(d0 = SocketBase or 0) -> d0 = session
;	A new, unconnected session.  With d0 = 0 the library opens
;	bsdsocket.library itself (for the calling task: sessions belong to
;	the task that made them).  Fails without a TCP/IP stack.
; VxFreeSession(a0 = session or 0)
;	Closes its connections and frees it.
; VxConnect(a0 = session, a1 = host name or dotted IP, d0 = port or 0)
;	Connects and reads the greeting.  d0 = 1 if ok.
; VxLogin(a0 = session, a1 = user or 0 (anonymous), a2 = password or 0)
;	Logs in, then asks the server what it can do (FEAT).  d0 = 1 if ok.
; VxCommand(a0 = session, a1 = command line without CR/LF)
;	Sends a command and reads its reply.  d0 = the reply code (0 when
;	the connection failed), the last line in vxs_Reply.
;	A connection that fails (in any call) is closed: vxs_Connected is
;	0 and the session can connect again.  A 421 reply (the server
;	closing it, as after an idle timeout) is such a failure
;	(VXERR_REFUSED, its words in vxs_Reply).
; VxQuit(a0 = session)
;	Says goodbye (QUIT) and closes the connection.  The session can
;	connect again.
; VxList(a0 = session, a1 = path or 0, d0 = VXL_ mode, a2 = hook)
;	Lists a directory.  The hook gets each line (a1, VXL_RAW and
;	VXL_NAMES) or each entry (a1 = VxEntry, VXL_ENTRIES: MLSD when the
;	server has it, else LIST parsed; "." and ".." are left out).  It
;	returns d0 = 0 to stop.  d0 = 1 if ok.
; VxRetr(a0 = session, a1 = remote path, d0 = offset, a2 = hook)
;	Fetches a file from offset d0 (REST).  The hook gets the data:
;	a1 = bytes, d0 = count; it returns d0 = 0 to stop.  d0 = 1 if ok.
; VxStor(a0 = session, a1 = remote path, d0 = VXS_ mode, a2 = hook)
;	Sends a file.  The hook fills a buffer: a1 = buffer, d0 = its
;	size; it returns d0 = the bytes put there, 0 at the end, -1 on an
;	error.  d0 = 1 if ok.
; VxParseLine(a0 = listing line, a1 = VxEntry) -> d0 = 1 if parsed
;	A LIST line (Unix, DOS/Windows style) or an MLSD fact line.  The
;	line is changed: the name and link are cut out of it.
; VxParseUrl(a0 = URL, a1 = VxUrl) -> d0 = 1 if ok
;	ftp://user:password@host:port/path;type=a.  The scheme may be left
;	out.  The path is decoded, relative to the login directory (a
;	leading %2F or a second / makes it absolute).  '#' is part of the
;	path (ftp:// has no fragments; Amiga patterns begin with it).
; VxErrorText(d0 = VXERR_ code) -> d0 = text
; VxGetFile(a0 = session, a1 = remote path, a2 = local file, d0 = VXG_)
;	Fetches a file into a local file.  VXG_RESUME goes on from the
;	local file's size.  The local file's date is set from the remote.
; VxPutFile(a0 = session, a1 = local file, a2 = remote path, d0 = VXS_)
;	Sends a local file.  VXS_RESUME goes on from the remote size.
; VxSize(a0 = session, a1 = path) -> d0 = size, -1 if not known
; VxPwd(a0 = session) -> d0 = vxs_Pwd (the current directory) or 0
; VxTime(a0 = session, a1 = path) -> d0 = modified (seconds since 1978)
;	or 0 (MDTM)
;--------------------------------------------------------------------
_LVOVxNewSession	equ	-30
_LVOVxFreeSession	equ	-36
_LVOVxConnect		equ	-42
_LVOVxLogin		equ	-48
_LVOVxCommand		equ	-54
_LVOVxQuit		equ	-60
_LVOVxList		equ	-66
_LVOVxRetr		equ	-72
_LVOVxStor		equ	-78
_LVOVxParseLine		equ	-84
_LVOVxParseUrl		equ	-90
_LVOVxErrorText		equ	-96
_LVOVxGetFile		equ	-102
_LVOVxPutFile		equ	-108
_LVOVxSize		equ	-114
_LVOVxPwd		equ	-120
_LVOVxTime		equ	-126

; VxList modes
VXL_RAW		equ	0		; LIST, the lines as they come
VXL_NAMES	equ	1		; NLST
VXL_ENTRIES	equ	2		; parsed (MLSD or LIST)

; VxStor / VxPutFile modes
VXS_STOR	equ	0
VXS_APPEND	equ	1		; APPE
VXS_RESUME	equ	2		; from the remote file's size

; VxGetFile flags
VXG_RESUME	equ	1		; from the local file's size

; vxs_Flags
VXF_ACTIVE	equ	1		; PORT instead of PASV
VXF_ASCII	equ	2		; TYPE A: line ends turned to LF
VXB_ACTIVE	equ	0
VXB_ASCII	equ	1

; vxs_Features (from FEAT)
VXC_MLSD	equ	1
VXC_SIZE	equ	2
VXC_REST	equ	4
VXC_MDTM	equ	8
VXC_EPSV	equ	16
VXC_UTF8	equ	32
VXC_NOPASV	equ	$100		; PASV refused: EPSV from then on

; error codes (vxs_Error)
VXERR_NONE	equ	0
VXERR_NOMEM	equ	1
VXERR_NOTCP	equ	2		; no bsdsocket.library
VXERR_RESOLVE	equ	3		; host not found
VXERR_CONNECT	equ	4
VXERR_SEND	equ	5
VXERR_RECV	equ	6
VXERR_TIMEOUT	equ	7
VXERR_ABORT	equ	8		; stopped (Ctrl-C, a hook)
VXERR_PROTOCOL	equ	9		; not an FTP server
VXERR_REFUSED	equ	10		; the server said no: vxs_Reply
VXERR_FILE	equ	11		; a local file
VXERR_URL	equ	12
VXERR_LOGIN	equ	13
VXERR_NOCONN	equ	14		; not connected
VXERR_COUNT	equ	15

;--------------------------------------------------------------------
; VxSession - what a program may read and set.  The rest is private.
;--------------------------------------------------------------------
	RSRESET
vxs_SocketBase	rs.l	1		; the bsdsocket.library used
vxs_UserData	rs.l	1		; the program's
vxs_WaitHook	rs.l	1		; d0 = socket, d1 = 0 read / 1 write:
					; d0 = 1 ready, 0 failed (it may set
					; vxs_Error, else VXERR_ABORT)
					; 0: the library waits (WaitSelect)
vxs_SigMask	rs.l	1		; more signals for its wait (Ctrl-C
					; always stops it)
vxs_SigHook	rs.l	1		; d0 = those received: d0 = 0 to go
					; on waiting, else stop
vxs_ProgressHook	rs.l	1		; during transfers: vxs_Bytes, vxs_Total
vxs_ReplyHook	rs.l	1		; each line from the server (a1)
vxs_Error	rs.l	1		; VXERR_
vxs_Code		rs.l	1		; the last reply's code
vxs_Flags	rs.l	1		; VXF_
vxs_Timeout	rs.l	1		; seconds without data (default 60)
vxs_Bytes	rs.l	1		; transferred (of this file, offset in)
vxs_Total	rs.l	1		; its size, -1 if not known
vxs_Offset	rs.l	1		; where the transfer began
vxs_Features	rs.l	1		; VXC_
vxs_Connected	rs.l	1		; 1 when connected
vxs_Port		rs.l	1		; connected to
vxs_Host		rs.b	256		; connected to
vxs_Reply	rs.b	512		; the last reply line ("226 Done")
vxs_Pwd		rs.b	1024		; the current directory (VxPwd)
VXS_PUBLIC	rs.b	0

;--------------------------------------------------------------------
; VxEntry - a directory entry (VxParseLine, VxList)
;--------------------------------------------------------------------
VXE_FILE		equ	0
VXE_DIR		equ	1
VXE_LINK		equ	2		; a link (to a file or a directory)

	RSRESET
vxe_Name		rs.l	1		; NUL terminated
vxe_Link		rs.l	1		; the link's target or 0
vxe_Type		rs.l	1		; VXE_
vxe_Size		rs.l	1		; bytes ($ffffffff: 4 GB or more)
vxe_Date		rs.l	1		; seconds since 1.1.1978, 0 unknown
vxe_Mode		rs.l	1		; Unix permissions (rwxrwxrwx), -1
VXE_SIZEOF	rs.b	0

;--------------------------------------------------------------------
; VxUrl - a parsed ftp:// URL (VxParseUrl)
;--------------------------------------------------------------------
VXU_USER		equ	128
VXU_HOST		equ	256
VXU_PATH		equ	1024

	RSRESET
vxu_Port		rs.l	1		; 21 if not given
vxu_Type		rs.l	1		; ";type=": 'a', 'i', 'd' or 0
vxu_Dir		rs.l	1		; 1 if the path ends with /
vxu_User		rs.b	VXU_USER		; "" = anonymous
vxu_Pass		rs.b	VXU_USER
vxu_Host		rs.b	VXU_HOST
vxu_Path		rs.b	VXU_PATH		; decoded; "" = the login directory
VXU_SIZEOF	rs.b	0

	ENDC	; VECTO_I
