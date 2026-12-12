package
	[
		Conn,
		Push,
	]
	{
		pf: platform "https://github.com/Karakatiza666/roc-cloudflare-workers/releases/download/0.0.12/DPWcTDdBdS1dqpjHiMJnu1GkneuUJDpiBBuLVTQQCurq.tar.zst",
		# TODO(release 0.0.4): roc-websocket 0.0.8 is not released. This is its local checkout (branch tls-0.0.8).
		# Switch to the 0.0.8 release URL (as the line above did for 0.0.5) before the tag, in src/main.roc and examples/*.roc.
		ws: "../../roc-websocket/src/main.roc",
	}
