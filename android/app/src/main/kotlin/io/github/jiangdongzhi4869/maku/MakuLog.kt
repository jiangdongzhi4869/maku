package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.util.Log
import org.json.JSONObject
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * In-app log store for the built-in playback modules (mpv, Vulkan renderer,
 * subtitle layer, player session). Only warning / error entries are recorded.
 *
 * Retention: warnings expire after 14 days; errors never expire by age. A hard
 * cap of 2000 entries applies to everything (oldest warnings go first, then
 * the oldest errors). Entries are appended as JSON Lines to
 * filesDir/logs/maku.log and compacted at startup, after midnight and when the
 * file grows past 1 MB.
 */
object MakuLog {
    private const val TAG = "MakuLog"
    private const val MAX_ENTRIES = 2000
    private const val WARN_TTL_MS = 14L * 24 * 60 * 60 * 1000
    private const val MAX_MESSAGE_CHARS = 4000
    private const val COMPACT_BYTES = 1024L * 1024L

    private data class Entry(
        val timeMs: Long,
        val level: Char,
        val module: String,
        val message: String,
    )

    private val lock = Any()
    private val entries = ArrayDeque<Entry>()
    private val pending = ArrayList<Entry>()
    private val io = Executors.newSingleThreadExecutor { r ->
        Thread(r, "maku-log").apply { isDaemon = true }
    }
    private var logFile: File? = null
    private var fileSize = 0L
    private var lastDay = ""
    private var sizeCompactedDay = ""
    private var flushScheduled = false
    private var needCompact = false

    /** Called from the Flutter engine setup; safe to call more than once. */
    fun init(context: Context) {
        synchronized(lock) {
            if (logFile != null) return
            val dir = File(context.applicationContext.filesDir, "logs")
            val f = File(dir, "maku.log")
            logFile = f
            fileSize = if (f.isFile) f.length() else 0L
            entries.addAll(readEntries(f))
            enforceRetentionLocked(System.currentTimeMillis())
            lastDay = dayOf(System.currentTimeMillis())
            needCompact = true
            scheduleFlushLocked()
        }
    }

    fun warn(module: String, message: String) {
        Log.w(tagFor(module), message)
        record('W', module, message)
    }

    fun error(module: String, message: String) {
        Log.e(tagFor(module), message)
        record('E', module, message)
    }

    /** Records one entry (no logcat output; native entries already went there). */
    fun record(
        level: Char,
        module: String,
        message: String,
        timeMs: Long = System.currentTimeMillis(),
    ) {
        val clean = redactLogCredentials(message)
            .replace('\n', ' ')
            .replace('\r', ' ')
            .replace('\t', ' ')
            .trim()
            .take(MAX_MESSAGE_CHARS)
        if (clean.isEmpty()) return
        val e = Entry(timeMs, if (level == 'E') 'E' else 'W', module, clean)
        synchronized(lock) {
            if (logFile == null) return
            entries.addLast(e)
            pending.add(e)
            val now = System.currentTimeMillis()
            val removed = enforceRetentionLocked(now)
            if (removed) needCompact = true
            val today = dayOf(now)
            if (today != lastDay) {
                lastDay = today
                needCompact = true
            }
            if (fileSize > COMPACT_BYTES && sizeCompactedDay != today) {
                sizeCompactedDay = today
                needCompact = true
            }
            scheduleFlushLocked()
        }
    }

    /** Newest first, maps ready for the method channel. */
    fun snapshot(): List<Map<String, Any>> = synchronized(lock) {
        entries.asReversed().map {
            mapOf<String, Any>(
                "t" to it.timeMs,
                "l" to it.level.toString(),
                "m" to it.module,
                "s" to it.message,
            )
        }
    }

    /** Removes every entry, in memory and in the file. */
    fun clear() {
        synchronized(lock) {
            entries.clear()
            pending.clear()
            needCompact = true
            scheduleFlushLocked()
        }
    }

    /** Pulls warnings/errors buffered by the native renderer/subtitle layer. */
    fun drainNativeLogs() {
        for (line in VulkanBridge.drainNativeLogs()) {
            val parts = line.split('\t', limit = 4)
            if (parts.size < 4) continue
            val ts = parts[0].toLongOrNull() ?: System.currentTimeMillis()
            val level = if (parts[1] == "E") 'E' else 'W'
            val module = when (parts[2]) {
                "MakuRenderer" -> "renderer"
                "MakuSubtitle" -> "subtitle"
                else -> parts[2]
            }
            record(level, module, parts[3], ts)
        }
    }

    private fun scheduleFlushLocked() {
        if (flushScheduled) return
        flushScheduled = true
        io.execute { flushLoop() }
    }

    private fun flushLoop() {
        while (true) {
            var toAppend: List<Entry>? = null
            var snapshot: List<Entry>? = null
            val f: File
            synchronized(lock) {
                val cur = logFile
                if (cur == null) {
                    flushScheduled = false
                    return
                }
                f = cur
                if (needCompact) {
                    needCompact = false
                    snapshot = entries.toList()
                    pending.clear()
                } else if (pending.isNotEmpty()) {
                    toAppend = pending.toList()
                    pending.clear()
                } else {
                    flushScheduled = false
                    return
                }
            }
            if (snapshot != null) {
                rewrite(f, snapshot)
                synchronized(lock) { fileSize = f.length() }
                continue
            }
            if (toAppend != null) {
                append(f, toAppend)
                synchronized(lock) {
                    fileSize = f.length()
                    val today = dayOf(System.currentTimeMillis())
                    if (fileSize > COMPACT_BYTES && sizeCompactedDay != today) {
                        sizeCompactedDay = today
                        needCompact = true
                    }
                }
            }
        }
    }

    private fun append(f: File, list: List<Entry>) {
        try {
            f.parentFile?.mkdirs()
            val sb = StringBuilder()
            for (e in list) sb.append(e.toJson()).append('\n')
            f.appendText(sb.toString(), Charsets.UTF_8)
        } catch (t: Throwable) {
            Log.w(TAG, "append failed: $t")
        }
    }

    private fun rewrite(f: File, list: List<Entry>) {
        try {
            f.parentFile?.mkdirs()
            val tmp = File(f.parentFile, f.name + ".tmp")
            val sb = StringBuilder()
            for (e in list) sb.append(e.toJson()).append('\n')
            tmp.writeText(sb.toString(), Charsets.UTF_8)
            if (!tmp.renameTo(f)) {
                tmp.copyTo(f, overwrite = true)
                tmp.delete()
            }
        } catch (t: Throwable) {
            Log.w(TAG, "rewrite failed: $t")
        }
    }

    private fun readEntries(f: File): List<Entry> {
        if (!f.isFile) return emptyList()
        val out = ArrayList<Entry>()
        try {
            f.forEachLine(Charsets.UTF_8) { line ->
                if (line.isEmpty()) return@forEachLine
                try {
                    val o = JSONObject(line)
                    out.add(
                        Entry(
                            timeMs = o.optLong("t"),
                            level = if (o.optString("l") == "E") 'E' else 'W',
                            module = o.optString("m"),
                            message = o.optString("s"),
                        )
                    )
                } catch (_: Throwable) {
                    // Skip a torn / malformed line.
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "read failed: $t")
        }
        return out
    }

    /** Returns true when something was removed. Old warnings go before old errors. */
    private fun enforceRetentionLocked(now: Long): Boolean {
        var changed = false
        val cutoff = now - WARN_TTL_MS
        val it = entries.iterator()
        while (it.hasNext()) {
            val e = it.next()
            if (e.level == 'W' && e.timeMs < cutoff) {
                it.remove()
                changed = true
            }
        }
        while (entries.size > MAX_ENTRIES) {
            var removedWarn = false
            for (i in entries.indices) {
                if (entries[i].level == 'W') {
                    entries.removeAt(i)
                    removedWarn = true
                    break
                }
            }
            if (!removedWarn) entries.removeFirst()
            changed = true
        }
        return changed
    }

    private fun tagFor(module: String): String = when (module) {
        "session" -> "MakuSession"
        "vulkan" -> "MakuVulkan"
        "engine" -> "maku-mpv"
        "player" -> "maku"
        else -> "maku-$module"
    }

    private fun Entry.toJson(): String {
        val o = JSONObject()
        o.put("t", timeMs)
        o.put("l", level.toString())
        o.put("m", module)
        o.put("s", message)
        return o.toString()
    }

    private fun dayOf(ts: Long): String =
        SimpleDateFormat("yyyyMMdd", Locale.US).format(Date(ts))
}

private val CREDENTIALS_IN_URL = Regex("([A-Za-z][A-Za-z0-9+.-]*://)[^/@\\s]+@")

/** Hides credentials embedded in URLs (ftp://user:pass@host). */
fun redactLogCredentials(text: String): String =
    CREDENTIALS_IN_URL.replace(text) { m -> m.groupValues[1] + "***@" }
