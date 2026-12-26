package io.github.jiangdongzhi4869.maku

import android.util.Log
import jcifs.CIFSContext
import jcifs.config.PropertyConfiguration
import jcifs.context.BaseContext
import jcifs.smb.NtlmPasswordAuthenticator
import jcifs.smb.SmbFile
import jcifs.smb.SmbRandomAccessFile
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.SecureRandom
import java.util.ArrayDeque
import java.util.Properties
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * SMB browsing + playback support (libmpv in this build has no smb:// protocol).
 *
 * Browsing uses jcifs (SMB2/3). For playback, files are exposed through a tiny
 * localhost HTTP proxy (`http://127.0.0.1:<port>/<token>`) that streams the SMB
 * file with Range support so mpv (FFmpeg http) can open it like a normal URL.
 */
object SmbSupport {
    private data class SmbLoc(
        val host: String,
        val port: Int?,
        val share: String,
        val pathSegs: List<String>,
    )

    private val baseCtx: CIFSContext by lazy {
        val p = Properties()
        p.setProperty("jcifs.smb.client.minVersion", "SMB202")
        p.setProperty("jcifs.smb.client.maxVersion", "SMB311")
        p.setProperty("jcifs.smb.client.enableSMB2", "true")
        p.setProperty("jcifs.smb.client.disableSMB1", "false")
        p.setProperty("jcifs.smb.client.responseTimeout", "20000")
        p.setProperty("jcifs.smb.client.soTimeout", "25000")
        p.setProperty("jcifs.smb.client.connTimeout", "15000")
        p.setProperty("jcifs.smb.client.dfs.disabled", "true")
        BaseContext(PropertyConfiguration(p))
    }

    private fun contextFor(username: String, password: String): CIFSContext {
        if (username.isEmpty()) return baseCtx
        var domain = ""
        var user = username
        val bs = username.indexOf('\\')
        if (bs >= 0) {
            domain = username.substring(0, bs)
            user = username.substring(bs + 1)
        }
        val auth = NtlmPasswordAuthenticator(domain, user, password)
        return baseCtx.withCredentials(auth)
    }

    /**
     * Decodes %XX UTF-8 escapes in one path segment without treating '+' as a
     * space (URLDecoder's form semantics break SMB names containing '+').
     */
    private fun decodeSegment(s: String): String {
        if ('%' !in s) return s
        val out = ByteArrayOutputStream()
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == '%' && i + 2 < s.length) {
                val hi = Character.digit(s[i + 1], 16)
                val lo = Character.digit(s[i + 2], 16)
                if (hi >= 0 && lo >= 0) {
                    out.write((hi shl 4) or lo)
                    i += 3
                    continue
                }
            }
            // Copy the whole code point so supplementary characters (emoji)
            // are not split into lone UTF-16 surrogates.
            val cp = s.codePointAt(i)
            val count = Character.charCount(cp)
            val bytes = s.substring(i, i + count).toByteArray(Charsets.UTF_8)
            out.write(bytes, 0, bytes.size)
            i += count
        }
        return String(out.toByteArray(), Charsets.UTF_8)
    }

    private fun parseUrl(url: String): SmbLoc {
        var s = url.trim()
        val scheme = s.indexOf("://")
        if (scheme >= 0) s = s.substring(scheme + 3)
        val slash = s.indexOf('/')
        var authority = if (slash >= 0) s.substring(0, slash) else s
        val rest = if (slash >= 0) s.substring(slash + 1) else ""
        val at = authority.lastIndexOf('@')
        if (at >= 0) authority = authority.substring(at + 1)
        var host = authority
        var port: Int? = null
        val colon = authority.lastIndexOf(':')
        if (colon > 0 && colon > authority.lastIndexOf(']')) {
            val p = authority.substring(colon + 1).toIntOrNull()
            if (p != null && p > 0) {
                host = authority.substring(0, colon)
                port = p
            }
        }
        require(host.isNotEmpty()) { "SMB 地址缺少主机名" }
        val segs = rest.split('/')
            .filter { it.isNotBlank() }
            .map { decodeSegment(it) }
        val share = segs.firstOrNull() ?: ""
        val sub = if (segs.size > 1) segs.drop(1) else emptyList()
        return SmbLoc(host, port, share, sub)
    }

    private fun smbUrl(loc: SmbLoc, relSegs: List<String>): String {
        val sb = StringBuilder("smb://")
        sb.append(loc.host)
        if (loc.port != null) sb.append(':').append(loc.port)
        sb.append('/')
        // jcifs' SmbFile expects raw (unencoded) share and path segments;
        // percent-encoded names fail with "network name cannot be found".
        // When the source URL has no share (server root, e.g. smb://host:445),
        // the first relative segment is the share name.
        val all = ArrayList<String>()
        if (loc.share.isNotEmpty()) all.add(loc.share)
        all.addAll(loc.pathSegs)
        all.addAll(relSegs)
        if (all.isNotEmpty()) {
            sb.append(all.joinToString("/"))
            sb.append('/')
        }
        return sb.toString()
    }

    private fun relSegsOf(relPath: String): List<String> =
        relPath.split('/').filter { it.isNotEmpty() }

    /** Lists directories/files under [relPath] relative to [url]. */
    fun list(url: String, username: String, password: String, relPath: String): List<Map<String, Any?>> {
        val loc = parseUrl(url)
        val target = smbUrl(loc, relSegsOf(relPath))
        val ctx = contextFor(username, password)
        val dir = SmbFile(target, ctx)
        val files = dir.listFiles()
        val out = ArrayList<Map<String, Any?>>()
        for (f in files) {
            val rawName = f.name.trimEnd('/')
            if (rawName.isEmpty() || rawName == "." || rawName == "..") continue
            val isDir = f.isDirectory
            val size = if (isDir) 0L else runCatching { f.length() }.getOrDefault(0L)
            out.add(mapOf("name" to rawName, "dir" to isDir, "size" to size))
        }
        return out
    }

    // ---- localhost HTTP proxy ----

    private const val MAX_TARGETS = 1024
    private const val MAX_HEADER_LINE = 64 * 1024

    private val targets = ConcurrentHashMap<String, Pair<String, CIFSContext>>()
    private val targetOrder = ArrayDeque<String>()
    private val tokenRng = SecureRandom()
    private var server: ServerSocket? = null

    @Volatile
    private var proxyPort: Int = 0

    // Bounded worker pool for proxy connections: a local app cannot exhaust
    // threads by opening many sockets at once.
    private val clientPool = ThreadPoolExecutor(
        2,
        4,
        30L,
        TimeUnit.SECONDS,
        ArrayBlockingQueue(32),
        { r -> Thread(r, "maku-smb-client").apply { isDaemon = true } },
        ThreadPoolExecutor.AbortPolicy(),
    ).apply { allowCoreThreadTimeOut(true) }

    @Synchronized
    private fun ensureServer() {
        if (server != null) return
        val ss = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
        server = ss
        proxyPort = ss.localPort
        Thread {
            while (!ss.isClosed) {
                try {
                    val sock = ss.accept()
                    try {
                        clientPool.execute { handle(sock) }
                    } catch (_: RejectedExecutionException) {
                        runCatching { sock.close() }
                    }
                } catch (e: Exception) {
                    if (!ss.isClosed) Log.w("maku-smb", "accept: ${e.message}")
                }
            }
        }.apply {
            isDaemon = true
            name = "maku-smb-proxy"
        }.start()
    }

    private fun newToken(): String {
        val bytes = ByteArray(16)
        tokenRng.nextBytes(bytes)
        return bytes.joinToString("") { "%02x".format(it.toInt() and 0xFF) }
    }

    /** Drops every registered playback token (called when leaving the SMB browser). */
    fun clearTargets() {
        synchronized(targets) {
            targets.clear()
            targetOrder.clear()
        }
    }

    /** Registers the SMB file and returns a localhost HTTP URL mpv can open. */
    fun playUrl(url: String, username: String, password: String, relPath: String): String {
        ensureServer()
        val loc = parseUrl(url)
        val target = smbUrl(loc, relSegsOf(relPath))
        val token = newToken()
        synchronized(targets) {
            targets[token] = Pair(target, contextFor(username, password))
            targetOrder.addLast(token)
            while (targets.size > MAX_TARGETS && targetOrder.isNotEmpty()) {
                val old = targetOrder.removeFirst()
                targets.remove(old)
            }
        }
        return "http://127.0.0.1:$proxyPort/$token"
    }

    private fun mimeFor(name: String): String {
        val ext = name.substringAfterLast('.', "").lowercase()
        return when (ext) {
            "mp4", "m4v" -> "video/mp4"
            "mkv" -> "video/x-matroska"
            "webm" -> "video/webm"
            "avi" -> "video/x-msvideo"
            "mov" -> "video/quicktime"
            "ts", "m2ts", "mts" -> "video/mp2t"
            "flv" -> "video/x-flv"
            "wmv" -> "video/x-ms-wmv"
            else -> "application/octet-stream"
        }
    }

    private fun writeResp(
        out: OutputStream,
        code: Int,
        msg: String,
        headers: Map<String, String>,
        body: ByteArray?,
    ) {
        val sb = StringBuilder("HTTP/1.1 $code $msg\r\n")
        var hasLen = false
        for ((k, v) in headers) {
            if (k.equals("Content-Length", ignoreCase = true)) hasLen = true
            sb.append(k).append(": ").append(v).append("\r\n")
        }
        if (!hasLen) sb.append("Content-Length: ").append(body?.size ?: 0).append("\r\n")
        sb.append("\r\n")
        out.write(sb.toString().toByteArray(Charsets.UTF_8))
        if (body != null) out.write(body)
        out.flush()
    }

    private fun handle(sock: Socket) {
        try {
            sock.soTimeout = 30000
            val ins = sock.getInputStream().buffered()
            val out = sock.getOutputStream().buffered()

            fun readLine(): String? {
                val sb = StringBuilder()
                while (true) {
                    val b = ins.read()
                    if (b < 0) return if (sb.isEmpty()) null else sb.toString()
                    if (b == '\n'.code) break
                    if (b != '\r'.code) {
                        // A request line / header longer than this is not a
                        // real player request; keep it from growing forever.
                        if (sb.length >= MAX_HEADER_LINE) {
                            throw IllegalArgumentException("HTTP header line too long")
                        }
                        sb.append(b.toChar())
                    }
                }
                return sb.toString()
            }

            val reqLine = readLine() ?: return
            val parts = reqLine.split(' ')
            if (parts.size < 2) return
            val method = parts[0].uppercase()
            val rawTarget = parts[1]
            var rangeHeader: String? = null
            while (true) {
                val h = readLine() ?: break
                if (h.isEmpty()) break
                val c = h.indexOf(':')
                if (c > 0) {
                    val k = h.substring(0, c).trim().lowercase()
                    val v = h.substring(c + 1).trim()
                    if (k == "range") rangeHeader = v
                }
            }
            val token = rawTarget.substringAfter('?', rawTarget).trimStart('/')
            val entry = targets[token]
            if (entry == null) {
                writeResp(out, 404, "Not Found", emptyMap(), null)
                return
            }
            val (smbPath, ctx) = entry
            val raf = try {
                // sharing = FILE_SHARE_READ (1): other readers allowed, no writers.
                SmbRandomAccessFile(smbPath, "r", 1, ctx)
            } catch (e: Exception) {
                Log.w("maku-smb", "open: ${e.message}")
                writeResp(out, 502, "Bad Gateway", emptyMap(), null)
                return
            }
            try {
                val total = raf.length()
                var start = 0L
                var end = total - 1
                var partial = false
                val rh = rangeHeader
                if (rh != null && rh.startsWith("bytes=")) {
                    val spec = rh.substring(6).split(',')[0].trim()
                    val dash = spec.indexOf('-')
                    if (dash >= 0) {
                        val s = spec.substring(0, dash).trim()
                        val e = spec.substring(dash + 1).trim()
                        if (s.isEmpty() && e.isNotEmpty()) {
                            val n = e.toLongOrNull() ?: 0L
                            start = (total - n).coerceAtLeast(0)
                        } else {
                            start = s.toLongOrNull() ?: 0L
                            if (e.isNotEmpty()) {
                                end = (e.toLongOrNull() ?: (total - 1)).coerceAtMost(total - 1)
                            }
                        }
                        partial = true
                        if (start > end || start >= total) {
                            writeResp(
                                out, 416, "Range Not Satisfiable",
                                mapOf("Content-Range" to "bytes */$total"), null,
                            )
                            return
                        }
                    }
                }
                if (total <= 0) {
                    writeResp(out, 200, "OK", mapOf("Content-Length" to "0"), null)
                    return
                }
                val len = end - start + 1
                val headers = mutableMapOf(
                    "Content-Type" to mimeFor(smbPath),
                    "Accept-Ranges" to "bytes",
                    "Content-Length" to len.toString(),
                    "Connection" to "close",
                )
                if (partial) headers["Content-Range"] = "bytes $start-$end/$total"
                writeResp(out, if (partial) 206 else 200, if (partial) "Partial Content" else "OK", headers, null)
                if (method != "HEAD") {
                    raf.seek(start)
                    val buf = ByteArray(64 * 1024)
                    var remaining = len
                    while (remaining > 0) {
                        val want = minOf(buf.size.toLong(), remaining).toInt()
                        val n = raf.read(buf, 0, want)
                        if (n <= 0) break
                        out.write(buf, 0, n)
                        remaining -= n
                    }
                    out.flush()
                }
            } finally {
                runCatching { raf.close() }
            }
        } catch (e: Exception) {
            Log.w("maku-smb", "proxy: ${e.message}")
        } finally {
            runCatching { sock.close() }
        }
    }
}
