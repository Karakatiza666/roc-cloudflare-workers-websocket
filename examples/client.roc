app [event!] {
	cfws: "../src/main.roc",
	pf: platform "https://github.com/Karakatiza666/roc-cloudflare-workers/releases/download/0.0.12/DPWcTDdBdS1dqpjHiMJnu1GkneuUJDpiBBuLVTQQCurq.tar.zst",
	# TODO(release 0.0.4): switch to the roc-websocket 0.0.8 release URL (local checkout until it is released).
	ws: "../../roc-websocket/src/main.roc",
}

## A Worker that connects out to a WebSocket server (`?url=ws://...`) through
## `Conn.connect` (`Ws.Connect`) and answers with what it saw.
##
## | Route | Does |
## | --- | --- |
## | `/talk` | subprotocols, a header, the extensions, text, bytes, `receive_within!`, `close!`, then `send!` and `close!` before the peer answers |
## | `/exchange?n=30` | `n` times: one message each way, then `Ws.close_and_wait!` at once |
## | `/peer_close` | the server closes: `Closed` by the peer from `receive!`, then the same closure from `send!` and `close!` |
## | `/stale` | `close!` on the connection value from before `Ws.close_and_wait!` |
## | `/errors` | `close!` with a code that may not be sent, `max_message` (Close 1009), a server that refuses |
import pf.Worker
import pf.Request
import pf.Response
import ws.Ws
import cfws.Conn

fetch! : Request => Try(Response, _)
fetch! = |req| {
	url = req.query("url") ?? ""
	text = match req.segments() {
		["talk"] => show(talk!(url))
		["exchange"] => show(exchange!(url, U64.from_str(req.query("n") ?? "1") ?? 1))
		["peer_close"] => show(peer_close!(url))
		["stale"] => show(stale!(url))
		["errors"] => errors!(url)
		["tls"] => tls!(url)
		["tls_default"] => tls_default!(url)
		_ => "no route"
	}
	Ok(Response.from_text(200, text))
}

show : Try(Str, Conn.Error) -> Str
show = |r| match r {
	Ok(s) => s
	Err(e) => "Err ${Str.inspect(e)}"
}

connect! : Ws.ConnectRequest => Try(Ws.Opened(Conn), Conn.Error)
connect! = |request| (Conn.connect.connect!)(request)

talk! : Str => Try(Str, Conn.Error)
talk! = |url| {
	opened = connect!({ url, protocols: ["chat", "v2"], headers: [("x-test", "yes")] })?
	c0 = opened.conn.send!(Text("info"))?
	(c1, info) = c0.receive!()?
	c2 = c1.send!(Binary([0, 1, 255]))?
	(c3, bytes) = c2.receive!()?
	c4 = c3.send!(Text("delay 300 late"))?
	(c5, first) = c4.receive_within!(50)?
	(c6, second) = c5.receive_within!(2_000)?
	c7 = c6.close!(1000, "done")?
	sent = c7.send!(Text("after"))
	again = c7.close!(4000, "again")
	final = c7.receive!()
	Ok(
		"protocol=${opened.protocol} extensions=${Str.inspect(opened.extensions)} info=${Str.inspect(info)} bytes=${Str.inspect(bytes)} first=${Str.inspect(first)} second=${Str.inspect(second)} sent=${Str.inspect(sent.map_ok(|_| {}))} again=${Str.inspect(again.map_ok(|_| {}))} final=${Str.inspect(final.map_ok(|(_, m)| m))}",
	)
}

## The sequence of the 1006 that the platform fixed: a message each way, then
## the close at once. The closures, counted.
exchange! : Str, U64 => Try(Str, Conn.Error)
exchange! = |url, n| {
	var $clean = 0.U64
	var $other = []
	var $i = 0
	while $i < n {
		opened = connect!({ url: url })?
		c0 = opened.conn.send!(Text("still"))?
		(c1, _) = c0.receive!()?
		closure = Ws.close_and_wait!(Conn.ops, c1, 1000, "")?
		if closure == { code: 1000, reason: "", clean: Bool.True, by: Us } {
			$clean = $clean + 1
		} else {
			$other = $other.append(closure)
		}
		$i = $i + 1
	}
	Ok("clean=${$clean.to_str()} other=${Str.inspect($other)}")
}

## The server closes with 4005: `receive!` gives the closure, then `send!` and
## `close!` give the same one.
peer_close! : Str => Try(Str, Conn.Error)
peer_close! = |url| {
	opened = connect!({ url: url })?
	c0 = opened.conn.send!(Text("close me"))?
	got = c0.receive!()
	sent = c0.send!(Text("late"))
	closed = c0.close!(1000, "")
	Ok("got=${Str.inspect(got.map_ok(|(_, m)| m))} sent=${Str.inspect(sent.map_ok(|_| {}))} close=${Str.inspect(closed.map_ok(|_| {}))}")
}

## A value from before the end of the close knows nothing of it; the runtime
## does.
stale! : Str => Try(Str, Conn.Error)
stale! = |url| {
	opened = connect!({ url: url })?
	closure = Ws.close_and_wait!(Conn.ops, opened.conn, 4001, "generic")?
	again = opened.conn.close!(1000, "")
	sent = opened.conn.send!(Text("x"))
	Ok("closure=${Str.inspect(closure)} close=${Str.inspect(again.map_ok(|_| {}))} send=${Str.inspect(sent.map_ok(|_| {}))}")
}

## Errors that are not closures.
errors! : Str => Str
errors! = |url| {
	limit = match connect!({ url, max_message: 10 }) {
		# "echo hi" is 7 bytes; "echo more than ten" is 18: Close 1009.
		Ok(opened) =>
			match opened.conn.send!(Text("hi")) {
				Ok(c0) =>
					match c0.receive!() {
						Ok((c1, small)) =>
							match c1.send!(Text("more than ten")) {
								Ok(c2) => "small=${Str.inspect(small)} large=${Str.inspect(c2.receive!().map_ok(|(_, m)| m))}"
								Err(e) => "Err ${Str.inspect(e)}"
							}
						Err(e) => "Err ${Str.inspect(e)}"
					}
				Err(e) => "Err ${Str.inspect(e)}"
			}
		Err(e) => "Err ${Str.inspect(e)}"
	}
	refused = connect!({ url: url.replace_each("ws://", "http://").concat("/no") }).map_ok(|_| {})
	codes = match connect!({ url: url }) {
		Ok(opened) => {
			bad = opened.conn.close!(1005, "").map_ok(|_| {})
			long = opened.conn.close!(1000, Str.repeat("r", 124)).map_ok(|_| {})
			# After two refused closes the connection is still open.
			still = match opened.conn.send!(Text("still")) {
				Ok(c) => c.receive!().map_ok(|(_, m)| m)
				Err(e) => Err(e)
			}
			_ = Ws.close_and_wait!(Conn.ops, opened.conn, 1000, "")
			"bad=${Str.inspect(bad)} long=${Str.inspect(long)} still=${Str.inspect(still)}"
		}
		Err(e) => "Err ${Str.inspect(e)}"
	}
	"limit ${limit} refused=${Str.inspect(refused)} ${codes}"
}

## The TLS settings of `Ws.ConnectRequest`. `url` is a plain `ws://` server.
## On a secure URL a `trust` other than `Default` is `Unsupported`, before
## `fetch` (the server sees no connection); `Default` and no `tls` go to
## `fetch`, and a failure there is what the runtime gives. A plain URL ignores
## `tls`.
tls! : Str => Str
tls! = |url| {
	secure = url.replace_each("ws://", "wss://")
	https = url.replace_each("ws://", "https://")
	pem = "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n".to_utf8()
	add_pem = connect!({ url: secure, tls: { trust: AddPem(pem) } }).map_ok(|_| {})
	danger = connect!({ url: secure, tls: { trust: DangerAcceptInvalidCerts } }).map_ok(|_| {})
	https_pem = connect!({ url: https, tls: { trust: AddPem(pem) } }).map_ok(|_| {})
	upper = connect!({ url: secure.with_ascii_uppercased(), tls: { trust: DangerAcceptInvalidCerts } }).map_ok(|_| {})
	plain = match connect!({ url, tls: { trust: AddPem(pem) } }) {
		Ok(opened) =>
			match opened.conn.send!(Text("tls")) {
				Ok(c0) =>
					match c0.receive!() {
						Ok((c1, reply)) => {
							_ = Ws.close_and_wait!(Conn.ops, c1, 1000, "")
							Ok(reply)
						}
						Err(e) => Err(e)
					}
				Err(e) => Err(e)
			}
		Err(e) => Err(e)
	}
	default = connect!({ url: secure, tls: { trust: Default } }).map_ok(|_| {})
	none = connect!({ url: secure }).map_ok(|_| {})
	"add_pem=${Str.inspect(add_pem)} danger=${Str.inspect(danger)} https_pem=${Str.inspect(https_pem)} upper=${Str.inspect(upper)} plain=${Str.inspect(plain)}\ndefault=${Str.inspect(default)}\nnone=${Str.inspect(none)}"
}

## A `Default` connect to a server with a certificate that no root signed.
## The runtime's failure stays what it is (`SocketErr`): no `TlsFailed`.
tls_default! : Str => Str
tls_default! = |url| {
	r = connect!({ url: url.replace_each("ws://", "wss://"), tls: { trust: Default } }).map_ok(|_| {})
	"default=${Str.inspect(r)}"
}

worker = Worker.new({ fetch!: fetch! })

event! = |e| worker.event!(e)
